import AVFoundation
import EditorCore
import Foundation
import Speech
import SwiftUI

/// Thread-safe audio tap state shared between the AVAudioEngine render thread and MainActor.
private final class VoiceAudioTapBridge: @unchecked Sendable {
    private let lock = NSLock()
    private var muted = false
    /// When VoiceProcessingIO is active on Apple Silicon Macs, `inputNode.outputFormat(forBus: 0)`
    /// can be 9 channels (channel 0 = voice-processed mic, channels 1–8 = telemetry). Extracting
    /// channel 0 to mono before `AVAudioConverter` avoids multi-channel downmix failures.
    private let monoFormat: AVAudioFormat?
    private let converter: AVAudioConverter?
    private let targetFormat: AVAudioFormat
    private let continuation: AsyncStream<AnalyzerInput>.Continuation
    private let onLevel: (@Sendable (Float) -> Void)?
    private var lastLevelDispatch: CFAbsoluteTime = 0

    init(
        sourceFormat: AVAudioFormat,
        targetFormat: AVAudioFormat,
        continuation: AsyncStream<AnalyzerInput>.Continuation,
        onLevel: (@Sendable (Float) -> Void)? = nil
    ) {
        self.targetFormat = targetFormat
        self.continuation = continuation
        self.onLevel = onLevel
        if sourceFormat.channelCount > 1,
           let mono = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sourceFormat.sampleRate, channels: 1, interleaved: false) {
            self.monoFormat = mono
            self.converter = (mono == targetFormat) ? nil : AVAudioConverter(from: mono, to: targetFormat)
        } else {
            self.monoFormat = nil
            self.converter = (sourceFormat == targetFormat) ? nil : AVAudioConverter(from: sourceFormat, to: targetFormat)
        }
    }

    func setMuted(_ value: Bool) {
        lock.lock()
        muted = value
        lock.unlock()
    }

    /// Installs the audio tap from a nonisolated context so the closure never inherits `@MainActor`
    /// isolation (Swift 6 traps on `RealtimeMessenger.mServiceQueue` if a tap closure is `@MainActor`).
    func install(on inputNode: AVAudioInputNode, format: AVAudioFormat) {
        inputNode.installTap(onBus: 0, bufferSize: 4096, format: format) { [weak self] buffer, _ in
            self?.handleBuffer(buffer)
        }
    }

    func handleBuffer(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        let isMuted = muted
        lock.unlock()
        guard !isMuted, buffer.frameLength > 0 else { return }

        let inputBuffer: AVAudioPCMBuffer
        if let monoFormat {
            guard let mono = extractChannel0(from: buffer, monoFormat: monoFormat) else { return }
            inputBuffer = mono
        } else {
            inputBuffer = buffer
        }

        reportLevelIfNeeded(from: inputBuffer)

        if let converter {
            guard let converted = convert(inputBuffer, using: converter, to: targetFormat) else { return }
            continuation.yield(AnalyzerInput(buffer: converted))
        } else if monoFormat != nil {
            continuation.yield(AnalyzerInput(buffer: inputBuffer))
        } else if let copy = copyBuffer(inputBuffer) {
            continuation.yield(AnalyzerInput(buffer: copy))
        }
    }

    private func reportLevelIfNeeded(from buffer: AVAudioPCMBuffer) {
        guard let onLevel else { return }
        let now = CFAbsoluteTimeGetCurrent()
        lock.lock()
        let elapsed = now - lastLevelDispatch
        if elapsed < 0.06 {
            lock.unlock()
            return
        }
        lastLevelDispatch = now
        lock.unlock()

        guard let samples = buffer.floatChannelData?[0] else { return }
        let count = Int(buffer.frameLength)
        guard count > 0 else { return }
        var sumSquares: Float = 0
        // Stride by 4 for cheap real-time RMS estimation.
        var i = 0
        var sampled = 0
        while i < count {
            let s = samples[i]
            sumSquares += s * s
            sampled += 1
            i += 4
        }
        let rms = sqrt(sumSquares / Float(max(sampled, 1)))
        // Map -55 dB ... -10 dB into 0.0 ... 1.0
        let db = 20.0 * log10(max(rms, 1e-5))
        let normalized = min(max((db + 55.0) / 45.0, 0.0), 1.0)
        onLevel(normalized)
    }

    private func extractChannel0(from buffer: AVAudioPCMBuffer, monoFormat: AVAudioFormat) -> AVAudioPCMBuffer? {
        guard let src = buffer.floatChannelData,
              let mono = AVAudioPCMBuffer(pcmFormat: monoFormat, frameCapacity: buffer.frameLength),
              let dst = mono.floatChannelData else {
            return nil
        }
        mono.frameLength = buffer.frameLength
        memcpy(dst[0], src[0], Int(buffer.frameLength) * MemoryLayout<Float>.size)
        return mono
    }

    private func copyBuffer(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let copy = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: buffer.frameLength) else {
            return nil
        }
        copy.frameLength = buffer.frameLength
        if let src = buffer.floatChannelData, let dst = copy.floatChannelData {
            let channels = Int(buffer.format.channelCount)
            let bytes = Int(buffer.frameLength) * MemoryLayout<Float>.size
            for ch in 0..<channels {
                memcpy(dst[ch], src[ch], bytes)
            }
            return copy
        }
        if let src = buffer.int16ChannelData, let dst = copy.int16ChannelData {
            let channels = Int(buffer.format.channelCount)
            let bytes = Int(buffer.frameLength) * MemoryLayout<Int16>.size
            for ch in 0..<channels {
                memcpy(dst[ch], src[ch], bytes)
            }
            return copy
        }
        return nil
    }

    private func convert(_ buffer: AVAudioPCMBuffer, using converter: AVAudioConverter, to format: AVAudioFormat) -> AVAudioPCMBuffer? {
        let ratio = format.sampleRate / max(1, buffer.format.sampleRate)
        let capacity = AVAudioFrameCount(ceil(Double(buffer.frameLength) * ratio)) + 16
        guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }
        var provided = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, outStatus in
            if provided {
                outStatus.pointee = .noDataNow
                return nil
            }
            provided = true
            outStatus.pointee = .haveData
            return buffer
        }
        guard status != .error, error == nil, output.frameLength > 0 else { return nil }
        return output
    }
}

/// Bridges `AVSpeechSynthesizerDelegate` callbacks back to MainActor (used as fallback when a voice
/// does not support `write(_:toBufferCallback:)`).
private final class VoiceSpeechDelegate: NSObject, AVSpeechSynthesizerDelegate, @unchecked Sendable {
    var onFinished: (@MainActor () -> Void)?

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let callback = onFinished
        Task { @MainActor in callback?() }
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        let callback = onFinished
        Task { @MainActor in callback?() }
    }
}

/// Plays `AVSpeechSynthesizer` audio through an `AVAudioPlayerNode` attached to the same
/// voice-processed `AVAudioEngine` as the microphone, enabling hardware acoustic echo cancellation
/// (AEC) and instant full-duplex barge-in. Falls back to `synthesizer.speak(_:)` for voices that
/// don't emit PCM buffers via `write(_:toBufferCallback:)`.
private final class VoiceTTSPlayer: @unchecked Sendable {
    private let lock = NSLock()
    private let playerNode: AVAudioPlayerNode
    private let outputFormat: AVAudioFormat
    private var converter: AVAudioConverter?
    private var converterInputFormat: AVAudioFormat?
    private var generation: UInt64 = 0
    private var pendingBuffers = 0
    private var synthesisEnded = false
    private var receivedAnyAudio = false
    private var active = false

    init(playerNode: AVAudioPlayerNode, outputFormat: AVAudioFormat) {
        self.playerNode = playerNode
        self.outputFormat = outputFormat
    }

    var isPlaying: Bool {
        lock.lock()
        defer { lock.unlock() }
        return active
    }

    func speak(
        _ text: String,
        voice: AVSpeechSynthesisVoice?,
        rate: Float,
        using synthesizer: AVSpeechSynthesizer,
        onFallbackSpeak: @escaping @MainActor @Sendable (String) -> Void,
        onFinished: @escaping @MainActor @Sendable () -> Void
    ) {
        lock.lock()
        generation &+= 1
        let myGen = generation
        pendingBuffers = 0
        synthesisEnded = false
        receivedAnyAudio = false
        active = true
        lock.unlock()

        playerNode.stop()
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }

        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = voice
        utterance.rate = rate

        synthesizer.write(utterance) { [weak self] buffer in
            guard let self else { return }
            self.handleWrittenBuffer(buffer, generation: myGen, text: text,
                                     onFallbackSpeak: onFallbackSpeak, onFinished: onFinished)
        }
    }

    func stop(synthesizer: AVSpeechSynthesizer) {
        lock.lock()
        generation &+= 1
        pendingBuffers = 0
        synthesisEnded = true
        active = false
        lock.unlock()

        playerNode.stop()
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }
    }

    private func handleWrittenBuffer(
        _ buffer: AVAudioBuffer,
        generation myGen: UInt64,
        text: String,
        onFallbackSpeak: @escaping @MainActor @Sendable (String) -> Void,
        onFinished: @escaping @MainActor @Sendable () -> Void
    ) {
        guard let pcm = buffer as? AVAudioPCMBuffer else { return }

        if pcm.frameLength == 0 {
            var shouldFallback = false
            var shouldFinish = false
            lock.lock()
            if generation == myGen {
                synthesisEnded = true
                if !receivedAnyAudio {
                    active = false
                    shouldFallback = true
                } else if pendingBuffers == 0 {
                    active = false
                    shouldFinish = true
                }
            }
            lock.unlock()

            if shouldFallback {
                Task { @MainActor in onFallbackSpeak(text) }
            } else if shouldFinish {
                Task { @MainActor in onFinished() }
            }
            return
        }

        guard let converted = convertToOutput(pcm) else { return }

        guard playerNode.engine?.isRunning == true else {
            var shouldFallback = false
            lock.lock()
            if generation == myGen {
                generation &+= 1
                pendingBuffers = 0
                synthesisEnded = true
                active = false
                shouldFallback = true
            }
            lock.unlock()
            if shouldFallback {
                Task { @MainActor in onFallbackSpeak(text) }
            }
            return
        }

        lock.lock()
        guard generation == myGen else {
            lock.unlock()
            return
        }
        receivedAnyAudio = true
        pendingBuffers += 1
        lock.unlock()

        playerNode.scheduleBuffer(converted, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            guard let self else { return }
            var shouldFinish = false
            self.lock.lock()
            if self.generation == myGen {
                self.pendingBuffers = max(0, self.pendingBuffers - 1)
                if self.synthesisEnded && self.pendingBuffers == 0 {
                    self.active = false
                    shouldFinish = true
                }
            }
            self.lock.unlock()
            if shouldFinish {
                Task { @MainActor in onFinished() }
            }
        }
        if !playerNode.isPlaying, playerNode.engine?.isRunning == true {
            playerNode.play()
        }
    }

    private func convertToOutput(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        if buffer.format == outputFormat {
            return buffer
        }
        lock.lock()
        if converterInputFormat != buffer.format || converter == nil {
            converter = AVAudioConverter(from: buffer.format, to: outputFormat)
            converterInputFormat = buffer.format
        }
        let activeConverter = converter
        lock.unlock()

        guard let activeConverter else { return nil }
        let ratio = outputFormat.sampleRate / max(1, buffer.format.sampleRate)
        let capacity = AVAudioFrameCount(ceil(Double(buffer.frameLength) * ratio)) + 16
        guard let output = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity) else { return nil }
        var provided = false
        var error: NSError?
        let status = activeConverter.convert(to: output, error: &error) { _, outStatus in
            if provided {
                outStatus.pointee = .noDataNow
                return nil
            }
            provided = true
            outStatus.pointee = .haveData
            return buffer
        }
        guard status != .error, error == nil, output.frameLength > 0 else { return nil }
        return output
    }
}

/// Per-window hands-free voice loop controller scoped to a single active chat pane.
/// Uses Apple's on-device `SpeechAnalyzer` + `SpeechTranscriber` (macOS 26+) for streaming STT,
/// the bundled `voice` skill (with AFM3 fallback) for spoken summaries, and `AVSpeechSynthesizer` for TTS.
@MainActor
final class ChatVoiceController: ObservableObject {
    @Published private(set) var activeChatID: SmartEntry.ID?
    @Published private(set) var phase: ChatVoicePhase = .idle
    @Published private(set) var liveTranscript: String = ""
    @Published private(set) var lastSpokenSummary: String = ""
    @Published private(set) var micLevel: Float = 0
    @Published private(set) var isMuted: Bool = false

    private weak var window: WorkspaceWindowModel?
    private var didAutoPinVoiceSkill = false

    private var audioEngine: AVAudioEngine?
    private var engineConfigObserver: NSObjectProtocol?
    private var tapBridge: VoiceAudioTapBridge?
    private var ttsPlayer: VoiceTTSPlayer?
    private var inputContinuation: AsyncStream<AnalyzerInput>.Continuation?
    private var analyzer: SpeechAnalyzer?
    private var recognizerTask: Task<Void, Never>?
    private var analyzerTask: Task<Void, Never>?
    private var silenceTask: Task<Void, Never>?
    private var summaryTask: Task<Void, Never>?
    private var startTask: Task<Void, Never>?

    private var finalizedSegments: [String] = []
    private var volatileSegment: String = ""
    private var lastToolCueDate: Date = .distantPast
    private var pendingApproval: AgentApprovalRequest?
    private var pendingUserInput: AgentUserInputRequest?
    private var pendingQuestionIndex: Int = 0
    private var collectedUserInputAnswers: [String: [String]] = [:]
    /// Tracks whether the current utterance began by interrupting TTS, so bare words like "skip" or
    /// "stop" silence playback without being sent as a chat message.
    private var currentUtteranceInterruptedSpeech = false

    private let synthesizer = AVSpeechSynthesizer()
    private let speechDelegate = VoiceSpeechDelegate()
    /// Phase to return to when the current TTS utterance finishes.
    private var postSpeechPhase: ChatVoicePhase = .listening
    /// Speech waiting for the person to finish the utterance they're in the middle of.
    private var heldSpeech: (text: String, verbatim: Bool, nextPhase: ChatVoicePhase)?

    private var isSpeakingAudio: Bool {
        (ttsPlayer?.isPlaying == true) || synthesizer.isSpeaking
    }

    init(window: WorkspaceWindowModel) {
        self.window = window
        self.synthesizer.delegate = speechDelegate
        self.speechDelegate.onFinished = { [weak self] in
            self?.handleSpeechFinished()
        }
    }

    func isActive(for chatID: SmartEntry.ID) -> Bool {
        activeChatID == chatID && phase.isActive
    }

    func toggle(for chatID: SmartEntry.ID) {
        if activeChatID == chatID && phase.isActive {
            stop()
        } else {
            start(for: chatID)
        }
    }

    func start(for chatID: SmartEntry.ID) {
        stop()
        guard let window, window.settings.bool(for: .agentVoiceEnabled) else { return }
        activeChatID = chatID
        phase = .starting
        liveTranscript = ""
        lastSpokenSummary = ""
        micLevel = 0
        isMuted = false
        finalizedSegments = []
        volatileSegment = ""
        pendingApproval = nil
        pendingUserInput = nil
        pendingQuestionIndex = 0
        collectedUserInputAnswers = [:]

        // Auto-pin the bundled `voice` skill if not already pinned on this chat.
        if let session = window.chats.session(chatID),
           !session.pinnedSkills.contains(where: { $0.caseInsensitiveCompare("voice") == .orderedSame }) {
            window.pinChatSkill("voice", to: chatID)
            didAutoPinVoiceSkill = true
        } else {
            didAutoPinVoiceSkill = false
        }

        startTask = Task { @MainActor [weak self] in
            await self?.beginAudioAndRecognition(for: chatID)
        }
    }

    func stop() {
        startTask?.cancel()
        startTask = nil
        silenceTask?.cancel()
        silenceTask = nil
        heldSpeech = nil
        summaryTask?.cancel()
        summaryTask = nil
        recognizerTask?.cancel()
        recognizerTask = nil
        analyzerTask?.cancel()
        analyzerTask = nil

        inputContinuation?.finish()
        inputContinuation = nil
        tapBridge = nil

        ttsPlayer?.stop(synthesizer: synthesizer)
        ttsPlayer = nil
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }

        if let observer = engineConfigObserver {
            NotificationCenter.default.removeObserver(observer)
            engineConfigObserver = nil
        }

        if let engine = audioEngine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            audioEngine = nil
        }

        if let existingAnalyzer = analyzer {
            analyzer = nil
            Task { await existingAnalyzer.cancelAndFinishNow() }
        }

        if let chatID = activeChatID, didAutoPinVoiceSkill {
            window?.unpinChatSkill("voice", from: chatID)
        }
        didAutoPinVoiceSkill = false
        activeChatID = nil
        phase = .idle
        liveTranscript = ""
        micLevel = 0
        isMuted = false
        finalizedSegments = []
        volatileSegment = ""
        pendingApproval = nil
        pendingUserInput = nil
        pendingQuestionIndex = 0
        collectedUserInputAnswers = [:]
        currentUtteranceInterruptedSpeech = false
    }

    /// Immediately sends whatever has been transcribed so far without waiting for the silence timeout.
    func sendTranscriptNow() {
        silenceTask?.cancel()
        silenceTask = nil
        commitCurrentUtterance()
    }

    /// Pauses or resumes microphone capture while keeping the voice session and `voice` skill active.
    func toggleMute() {
        guard phase.isActive else { return }
        isMuted.toggle()
        tapBridge?.setMuted(isMuted)
        if isMuted {
            silenceTask?.cancel()
            silenceTask = nil
            micLevel = 0
            releaseHeldSpeech()
        }
    }

    /// Stops current speech output and returns to listening right away.
    func interruptSpeaking() {
        guard isSpeakingAudio || phase == .speaking else { return }
        ttsPlayer?.stop(synthesizer: synthesizer)
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }
        handleSpeechFinished()
    }

    // MARK: - Hooks from WorkspaceWindowModel chat lifecycle

    func handleChatEvent(_ event: AgentEvent, for chatID: SmartEntry.ID, providerName: String) {
        guard activeChatID == chatID, phase.isActive else { return }

        switch event {
        case let .approvalRequested(request):
            pendingApproval = request
            let prompt = VoiceToolProgressFormatter.approvalPrompt(for: request, providerName: providerName)
            phase = .awaitingApproval(requestID: request.id, summary: request.summary)
            speak(prompt, verbatim: true, then: .awaitingApproval(requestID: request.id, summary: request.summary))

        case let .approvalResolved(id):
            if pendingApproval?.id == id {
                pendingApproval = nil
                heldSpeech = nil
                if case .awaitingApproval = phase {
                    phase = .thinking
                } else if case .awaitingApproval = postSpeechPhase {
                    postSpeechPhase = .thinking
                }
            }

        case let .userInputRequested(request):
            guard !request.questions.isEmpty else { return }
            pendingUserInput = request
            pendingQuestionIndex = 0
            collectedUserInputAnswers = [:]
            let prompt = VoiceToolProgressFormatter.userInputPrompt(
                for: request,
                questionIndex: 0,
                providerName: providerName
            )
            let nextPhase = ChatVoicePhase.awaitingQuestion(
                requestID: request.id,
                prompt: request.questions[0].question
            )
            phase = nextPhase
            speak(prompt, then: nextPhase)

        case let .userInputResolved(id):
            if pendingUserInput?.id == id {
                pendingUserInput = nil
                pendingQuestionIndex = 0
                collectedUserInputAnswers = [:]
                heldSpeech = nil
                if case .awaitingQuestion = phase {
                    phase = .thinking
                } else if case .awaitingQuestion = postSpeechPhase {
                    postSpeechPhase = .thinking
                }
            }

        case .toolStarted, .fileEdited:
            guard case .thinking = phase, !isSpeakingAudio, silenceTask == nil else { return }
            let now = Date()
            guard now.timeIntervalSince(lastToolCueDate) >= 6.0 else { return }
            if let cue = VoiceToolProgressFormatter.cue(for: event) {
                lastToolCueDate = now
                speak(cue, then: .thinking)
            }

        default:
            break
        }
    }

    func handleTurnStarted(for chatID: SmartEntry.ID) {
        guard activeChatID == chatID, phase.isActive else { return }
        summaryTask?.cancel()
        summaryTask = nil
        pendingApproval = nil
        pendingUserInput = nil
        pendingQuestionIndex = 0
        collectedUserInputAnswers = [:]
        lastToolCueDate = Date()
        if !isSpeakingAudio {
            phase = .thinking
        } else {
            postSpeechPhase = .thinking
        }
    }

    func handleTurnFinished(for chatID: SmartEntry.ID) {
        guard activeChatID == chatID, phase.isActive, let window,
              let session = window.chats.session(chatID) else { return }
        heldSpeech = nil
        pendingApproval = nil
        pendingUserInput = nil
        pendingQuestionIndex = 0
        collectedUserInputAnswers = [:]

        // Grab the latest assistant reply from this turn.
        guard let lastAssistant = session.messages.last(where: { $0.role == .assistant }),
              !lastAssistant.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            phase = .listening
            return
        }

        let extracted = VoiceReplyExtraction.extract(from: lastAssistant.text)
        if let spoken = extracted.spoken, !spoken.isEmpty {
            // Fast path: the `voice` skill produced a `<spoken>` summary — zero AFM latency.
            speak(spoken, then: .listening)
            return
        }

        if !VoiceReplyExtraction.needsAFMSummary(visibleText: extracted.visible, extractedSpoken: nil) {
            let direct = VoiceReplyExtraction.cleanForSpeech(extracted.visible)
            if !direct.isEmpty {
                speak(direct, then: .listening)
            } else {
                phase = .listening
            }
            return
        }

        // Fallback path: ask AFM3 to summarize, falling back deterministically if unavailable.
        let lastUserPrompt = session.messages.last(where: { $0.role == .user })?.text ?? ""
        let editedFiles = session.reviews.last?.changes.map(\.path) ?? []
        let request = VoiceReplySummaryRequest(
            userPrompt: lastUserPrompt,
            replyText: lastAssistant.text,
            editedFiles: editedFiles
        )
        let fallback = VoiceReplyExtraction.deterministicSpokenFallback(from: lastAssistant.text)

        guard window.settings.bool(for: .intelligenceEnabled),
              window.intelligenceAvailability.isAvailable else {
            if !fallback.isEmpty {
                speak(fallback, then: .listening)
            } else {
                phase = .listening
            }
            return
        }

        let provider = window.intelligenceProvider
        summaryTask?.cancel()
        summaryTask = Task { @MainActor [weak self] in
            let summary = await Task.detached(priority: .userInitiated) {
                await provider.summarizeVoiceReply(request)
            }.value
            guard let self, !Task.isCancelled, self.activeChatID == chatID, self.phase.isActive else { return }
            let toSpeak = (summary?.isEmpty == false ? summary : nil) ?? fallback
            if !toSpeak.isEmpty {
                self.speak(toSpeak, then: .listening)
            } else {
                self.phase = .listening
            }
        }
    }

    func handleTurnStopped(for chatID: SmartEntry.ID) {
        guard activeChatID == chatID, phase.isActive else { return }
        summaryTask?.cancel()
        summaryTask = nil
        heldSpeech = nil
        pendingApproval = nil
        pendingUserInput = nil
        pendingQuestionIndex = 0
        collectedUserInputAnswers = [:]
        if isSpeakingAudio || phase == .speaking {
            postSpeechPhase = .listening
        } else {
            phase = .listening
        }
    }

    func handleChatClosed(_ chatID: SmartEntry.ID) {
        if activeChatID == chatID {
            stop()
        }
    }

    // MARK: - Private: SpeechAnalyzer + AVAudioEngine

    private func beginAudioAndRecognition(for chatID: SmartEntry.ID) async {
        // 1. Microphone permission
        let micGranted = await AVCaptureDevice.requestAccess(for: .audio)
        guard !Task.isCancelled, activeChatID == chatID else { return }
        guard micGranted else {
            phase = .error("Microphone permission denied. Enable it in System Settings › Privacy & Security › Microphone.")
            return
        }

        // 2. SpeechTranscriber availability & on-device model assets
        guard SpeechTranscriber.isAvailable else {
            phase = .error("On-device speech recognition is not available on this Mac.")
            return
        }

        let locale = await SpeechTranscriber.supportedLocale(equivalentTo: .current)
            ?? Locale(identifier: "en_US")
        let transcriber = SpeechTranscriber(locale: locale, preset: .progressiveTranscription)

        let assetStatus = await AssetInventory.status(forModules: [transcriber])
        guard !Task.isCancelled, activeChatID == chatID else { return }
        switch assetStatus {
        case .unsupported:
            phase = .error("Speech recognition is not supported for \(locale.identifier).")
            return
        case .supported, .downloading:
            do {
                if let installRequest = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                    try await installRequest.downloadAndInstall()
                }
            } catch {
                phase = .error("Couldn’t download speech model: \(error.localizedDescription)")
                return
            }
        case .installed:
            break
        @unknown default:
            break
        }

        guard !Task.isCancelled, activeChatID == chatID else { return }

        // 3. Configure AVAudioEngine: prefer hardware voice processing (AEC) + shared TTS player,
        //    and automatically fall back to standard input if the current audio route rejects
        //    VoiceProcessingIO (e.g., CoreAudio error -10875 on mismatched input/output devices).
        let setup: (
            engine: AVAudioEngine,
            bridge: VoiceAudioTapBridge,
            ttsPlayer: VoiceTTSPlayer?,
            stream: AsyncStream<AnalyzerInput>,
            continuation: AsyncStream<AnalyzerInput>.Continuation,
            targetFormat: AVAudioFormat
        )
        do {
            setup = try await startAudioEngine(enableVoiceProcessing: true, transcriber: transcriber)
        } catch {
            do {
                setup = try await startAudioEngine(enableVoiceProcessing: false, transcriber: transcriber)
            } catch {
                phase = .error("Couldn’t start microphone: \(error.localizedDescription)")
                return
            }
        }

        guard !Task.isCancelled, activeChatID == chatID else {
            setup.engine.inputNode.removeTap(onBus: 0)
            setup.engine.stop()
            setup.continuation.finish()
            return
        }

        self.audioEngine = setup.engine
        self.tapBridge = setup.bridge
        // Mute may have been pressed while voice mode was still starting.
        setup.bridge.setMuted(isMuted)
        self.ttsPlayer = setup.ttsPlayer
        self.inputContinuation = setup.continuation

        if let oldObserver = engineConfigObserver {
            NotificationCenter.default.removeObserver(oldObserver)
        }
        engineConfigObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: setup.engine,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.activeChatID == chatID, self.phase.isActive,
                      let engine = self.audioEngine, !engine.isRunning else { return }
                do {
                    try engine.start()
                } catch {
                    engine.inputNode.removeTap(onBus: 0)
                    engine.stop()
                    self.audioEngine = nil
                    self.tapBridge = nil
                    self.ttsPlayer = nil
                    self.phase = .error("Audio device changed. Restart Voice Mode to reconnect.")
                }
            }
        }

        let newAnalyzer = SpeechAnalyzer(modules: [transcriber])
        self.analyzer = newAnalyzer

        let context = AnalysisContext()
        context.contextualStrings[.general] = buildContextualStrings()
        try? await newAnalyzer.setContext(context)

        do {
            try await newAnalyzer.prepareToAnalyze(in: setup.targetFormat)
        } catch {
            setup.engine.inputNode.removeTap(onBus: 0)
            setup.engine.stop()
            self.audioEngine = nil
            phase = .error("Couldn’t prepare speech recognizer: \(error.localizedDescription)")
            return
        }

        guard !Task.isCancelled, activeChatID == chatID else { return }

        let stream = setup.stream

        // Determine initial phase based on whether the chat is already running.
        if let session = window?.chats.session(chatID), session.isRunning {
            if let approval = session.run.pendingApprovals.first {
                pendingApproval = approval
                phase = .awaitingApproval(requestID: approval.id, summary: approval.summary)
            } else if let userInput = session.run.pendingUserInputs.first, !userInput.questions.isEmpty {
                pendingUserInput = userInput
                pendingQuestionIndex = 0
                collectedUserInputAnswers = [:]
                phase = .awaitingQuestion(requestID: userInput.id, prompt: userInput.questions[0].question)
            } else {
                phase = .thinking
            }
        } else {
            phase = .listening
        }

        // Start feeding audio to SpeechAnalyzer
        analyzerTask = Task { [weak self] in
            do {
                try await newAnalyzer.start(inputSequence: stream)
            } catch {
                await MainActor.run {
                    guard let self, self.activeChatID == chatID, self.phase.isActive else { return }
                    self.phase = .error("Speech recognition stopped: \(error.localizedDescription)")
                }
            }
        }

        // Consume streaming transcription results
        recognizerTask = Task { @MainActor [weak self] in
            do {
                for try await result in transcriber.results {
                    guard let self, self.activeChatID == chatID else { break }
                    self.handleTranscriptionResult(result)
                }
            } catch is CancellationError {
                return
            } catch {
                guard let self, self.activeChatID == chatID, self.phase.isActive else { return }
                self.phase = .error("Speech recognition error: \(error.localizedDescription)")
            }
        }
    }

    private func startAudioEngine(
        enableVoiceProcessing: Bool,
        transcriber: SpeechTranscriber
    ) async throws -> (
        engine: AVAudioEngine,
        bridge: VoiceAudioTapBridge,
        ttsPlayer: VoiceTTSPlayer?,
        stream: AsyncStream<AnalyzerInput>,
        continuation: AsyncStream<AnalyzerInput>.Continuation,
        targetFormat: AVAudioFormat
    ) {
        let engine = AVAudioEngine()
        let inputNode = engine.inputNode
        var player: VoiceTTSPlayer?

        if enableVoiceProcessing {
            try inputNode.setVoiceProcessingEnabled(true)
        }

        let inputFormat = inputNode.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            throw NSError(domain: "ChatVoice", code: -1,
                          userInfo: [NSLocalizedDescriptionKey: "No audio input device available."])
        }

        if enableVoiceProcessing {
            // AVAudioIONode.h: "The output format of the input node and the input format of the
            // output node have to be the same" when voice processing is enabled, otherwise
            // VoiceProcessingIO fails initialization with -10875. Connect `playerNode` in mono
            // so TTS converts 1ch -> 1ch cleanly while `mainMixerNode` adapts to `inputFormat`.
            let playerNode = AVAudioPlayerNode()
            engine.attach(playerNode)
            let playerFormat = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: inputFormat.sampleRate,
                channels: 1,
                interleaved: false
            ) ?? inputFormat
            engine.connect(playerNode, to: engine.mainMixerNode, format: playerFormat)
            engine.connect(engine.mainMixerNode, to: engine.outputNode, format: inputFormat)
            player = VoiceTTSPlayer(playerNode: playerNode, outputFormat: playerFormat)
        }

        let targetFormat = await SpeechAnalyzer.bestAvailableAudioFormat(
            compatibleWith: [transcriber],
            considering: inputFormat
        ) ?? inputFormat

        let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream(bufferingPolicy: .bufferingNewest(32))
        let bridge = VoiceAudioTapBridge(
            sourceFormat: inputFormat,
            targetFormat: targetFormat,
            continuation: continuation,
            onLevel: { [weak self] level in
                Task { @MainActor [weak self] in
                    self?.updateMicLevel(level)
                }
            }
        )
        bridge.install(on: inputNode, format: inputFormat)

        do {
            engine.prepare()
            try engine.start()
        } catch {
            inputNode.removeTap(onBus: 0)
            engine.stop()
            continuation.finish()
            throw error
        }

        return (engine, bridge, player, stream, continuation, targetFormat)
    }

    /// Builds a bounded list of Pre and workspace terms to bias `SpeechTranscriber` via `AnalysisContext`.
    private func buildContextualStrings() -> [String] {
        var seen: Set<String> = []
        var terms: [String] = []
        func add(_ raw: String) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.count >= 2, trimmed.count <= 48 else { return }
            let key = trimmed.lowercased()
            if seen.insert(key).inserted {
                terms.append(trimmed)
            }
        }

        for core in ["Pre", "Voice Mode", "Claude", "Codex", "Antigravity", "EditorCore",
                     "Worktree", "Find in Files", "Settings", "Terminal", "Markdown", "Swift"] {
            add(core)
        }
        if let mainName = window?.mainFolder?.lastPathComponent {
            add(mainName)
        }
        if let window {
            // Prioritize currently open panes and recent sidebar files.
            for id in window.area.shownEntries {
                guard let entry = window.entry(id: id) else { continue }
                let stem = URL(fileURLWithPath: entry.title).deletingPathExtension().lastPathComponent
                add(stem)
                if terms.count >= 48 { break }
            }
            if terms.count < 48 {
                for entry in window.recentFiles.entries.prefix(20) {
                    let stem = URL(fileURLWithPath: entry.title).deletingPathExtension().lastPathComponent
                    add(stem)
                    if terms.count >= 48 { break }
                }
            }
        }
        return terms
    }

    private func updateMicLevel(_ level: Float) {
        guard phase.isActive else {
            micLevel = 0
            return
        }
        // Fast attack, smooth decay so speech peaks feel responsive without jitter.
        let alpha: Float = level > micLevel ? 0.65 : 0.35
        micLevel = micLevel + alpha * (level - micLevel)
    }

    private func handleTranscriptionResult(_ result: SpeechTranscriber.Result) {
        let text = String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)

        // Full-duplex barge-in: if Pre is currently speaking, ignore residual speaker echo
        // and immediately interrupt TTS as soon as real user speech arrives.
        if isSpeakingAudio || phase == .speaking {
            guard !text.isEmpty else { return }
            if VoiceEchoFilter.isLikelyEcho(text, spokenText: lastSpokenSummary) {
                return
            }
            stopSpeakingForBargeIn()
        }

        if result.isFinal {
            if !text.isEmpty {
                finalizedSegments.append(text)
            }
            volatileSegment = ""
        } else {
            volatileSegment = text
        }

        let combined = (finalizedSegments + (volatileSegment.isEmpty ? [] : [volatileSegment]))
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard combined != liveTranscript else { return }
        liveTranscript = combined

        scheduleSilenceCommit()
    }

    private func stopSpeakingForBargeIn() {
        ttsPlayer?.stop(synthesizer: synthesizer)
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }
        finalizedSegments = []
        volatileSegment = ""
        liveTranscript = ""
        currentUtteranceInterruptedSpeech = true
        phase = postSpeechPhase
    }

    private func scheduleSilenceCommit() {
        silenceTask?.cancel()
        silenceTask = nil

        let text = liveTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            releaseHeldSpeech()
            return
        }

        let isRunning = activeChatID.flatMap { window?.chats.session($0)?.isRunning } ?? false
        let answeringQuestion = heldSpeech == nil && pendingUserInput != nil
            && (pendingUserInput?.questions.indices.contains(pendingQuestionIndex) == true)
        let isCommand = VoiceCommandMatcher.match(
            text,
            awaitingApproval: pendingApproval != nil && heldSpeech == nil,
            isTurnRunning: isRunning && !answeringQuestion
        ) != nil
        // Short delay for explicit voice commands ("allow", "stop"), configurable pause for full prompts.
        let configuredSeconds = window?.settings.double(for: .agentVoiceSilenceSeconds) ?? 1.6
        let clampedSeconds = min(max(configuredSeconds, 0.6), 4.0)
        let delayMs: UInt64 = isCommand ? 850 : UInt64((clampedSeconds * 1000.0).rounded())

        silenceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(delayMs))
            guard let self, !Task.isCancelled else { return }
            self.commitCurrentUtterance()
        }
    }

    private func commitCurrentUtterance() {
        silenceTask = nil
        // With speech held, the person hasn't heard the prompt yet, so this isn't an answer to it.
        deliverCurrentUtterance(answersPrompt: heldSpeech == nil)
        releaseHeldSpeech()
    }

    private func releaseHeldSpeech() {
        guard let held = heldSpeech else { return }
        heldSpeech = nil
        // Ending voice mode, or a newer "Stopped.", replaces it.
        guard let chatID = activeChatID, phase.isActive, phase != .speaking else { return }
        let running = window?.chats.session(chatID)?.isRunning == true
        speak(held.text, verbatim: held.verbatim,
              then: held.nextPhase == .listening && running ? .thinking : held.nextPhase)
    }

    private func deliverCurrentUtterance(answersPrompt: Bool) {
        let utterance = liveTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        let interruptedSpeech = currentUtteranceInterruptedSpeech
        currentUtteranceInterruptedSpeech = false
        finalizedSegments = []
        volatileSegment = ""
        liveTranscript = ""

        guard !utterance.isEmpty, let chatID = activeChatID, let window else { return }
        let isRunning = window.chats.session(chatID)?.isRunning ?? false
        let answeringQuestion = answersPrompt && pendingUserInput != nil
            && (pendingUserInput?.questions.indices.contains(pendingQuestionIndex) == true)

        if let command = VoiceCommandMatcher.match(
            utterance,
            awaitingApproval: pendingApproval != nil && answersPrompt,
            isTurnRunning: isRunning && !answeringQuestion
        ) {
            executeVoiceCommand(command, in: chatID)
            return
        }

        // If the user only said a bare barge-in word (e.g. "skip", "stop", "quiet") to silence TTS
        // while idle, don't send that word as a chat message.
        if interruptedSpeech && !isRunning && pendingApproval == nil {
            let bare = utterance.lowercased().trimmingCharacters(in: .punctuationCharacters.union(.whitespaces))
            let bargeInOnly: Set<String> = ["stop", "skip", "pause", "quiet", "shush", "cancel", "never mind", "nevermind"]
            if bargeInOnly.contains(bare) {
                return
            }
        }

        // If waiting for approval and the user said something else, remind them instead of queueing a prompt.
        if answersPrompt, let approval = pendingApproval {
            repeatApprovalPrompt(approval, in: chatID)
            return
        }

        // If waiting on an agent question card, match spoken option/free-text or cancel.
        if answersPrompt, let userInput = pendingUserInput,
           userInput.questions.indices.contains(pendingQuestionIndex) {
            let question = userInput.questions[pendingQuestionIndex]
            let providerName = window.chats.session(chatID)?.provider.displayName ?? "The agent"
            switch VoiceUserInputMatcher.match(utterance, for: question) {
            case .cancel:
                pendingUserInput = nil
                pendingQuestionIndex = 0
                collectedUserInputAnswers = [:]
                window.answerChatUserInput(chatID, request: userInput, response: .cancelled)
                phase = .thinking
            case .answer(let values):
                collectedUserInputAnswers[question.id] = values
                let nextIndex = pendingQuestionIndex + 1
                if userInput.questions.indices.contains(nextIndex) {
                    pendingQuestionIndex = nextIndex
                    let nextPrompt = VoiceToolProgressFormatter.userInputPrompt(
                        for: userInput,
                        questionIndex: nextIndex,
                        providerName: providerName
                    )
                    let nextPhase = ChatVoicePhase.awaitingQuestion(
                        requestID: userInput.id,
                        prompt: userInput.questions[nextIndex].question
                    )
                    phase = nextPhase
                    speak(nextPrompt, then: nextPhase)
                } else {
                    let answers = collectedUserInputAnswers
                    pendingUserInput = nil
                    pendingQuestionIndex = 0
                    collectedUserInputAnswers = [:]
                    window.answerChatUserInput(chatID, request: userInput, response: .submitted(answers))
                    phase = .thinking
                }
            case .unmatched:
                let repeatPrompt = VoiceToolProgressFormatter.userInputPrompt(
                    for: userInput,
                    questionIndex: pendingQuestionIndex,
                    providerName: providerName
                )
                speak(repeatPrompt, then: .awaitingQuestion(requestID: userInput.id, prompt: question.question))
            }
            return
        }

        // Send the transcribed utterance to the active chat (steers if running & supported, else sends/queues).
        let composer = window.chatComposer(for: chatID)
        composer.text = utterance
        window.sendChat(chatID)
        phase = .thinking
    }

    private func executeVoiceCommand(_ command: VoiceCommand, in chatID: SmartEntry.ID) {
        guard let window else { return }
        switch command {
        case .exitVoiceMode:
            stop()
        case .stopTurn:
            window.stopChat(chatID)
            pendingApproval = nil
            pendingUserInput = nil
            speak("Stopped.", then: .listening)
        case .approveOnce:
            guard let approval = pendingApproval else { return }
            guard !VoiceToolProgressFormatter.needsClickToAllow(approval) else {
                repeatApprovalPrompt(approval, in: chatID)
                return
            }
            pendingApproval = nil
            window.answerChatApproval(chatID, request: approval, decision: .approveOnce)
            phase = .thinking
        case .approveForSession:
            guard let approval = pendingApproval else { return }
            guard !VoiceToolProgressFormatter.needsClickToAllow(approval) else {
                repeatApprovalPrompt(approval, in: chatID)
                return
            }
            pendingApproval = nil
            window.answerChatApproval(chatID, request: approval, decision: .approveForSession)
            phase = .thinking
        case .deny:
            guard let approval = pendingApproval else { return }
            pendingApproval = nil
            window.answerChatApproval(chatID, request: approval, decision: .deny)
            phase = .thinking
        }
    }

    private func repeatApprovalPrompt(_ approval: AgentApprovalRequest, in chatID: SmartEntry.ID) {
        let providerName = window?.chats.session(chatID)?.provider.displayName ?? "The agent"
        speak(VoiceToolProgressFormatter.approvalPrompt(for: approval, providerName: providerName),
              verbatim: true,
              then: .awaitingApproval(requestID: approval.id, summary: approval.summary))
    }

    // MARK: - Private: Full-duplex TTS with hardware AEC & barge-in

    /// `verbatim` skips Markdown cleanup, which would drop parts of a command.
    private func speak(_ text: String, verbatim: Bool = false, then nextPhase: ChatVoicePhase) {
        let clean = verbatim ? text : VoiceReplyExtraction.cleanForSpeech(text)
        guard !clean.isEmpty else {
            phase = nextPhase
            return
        }
        // Don't talk over, or throw away, words that haven't been sent yet.
        if silenceTask != nil {
            heldSpeech = (text, verbatim, nextPhase)
            return
        }

        finalizedSegments = []
        volatileSegment = ""
        liveTranscript = ""
        currentUtteranceInterruptedSpeech = false

        postSpeechPhase = nextPhase
        lastSpokenSummary = clean
        phase = .speaking

        let configuredVoiceID = window?.settings.string(for: .agentVoiceIdentifier) ?? ""
        let resolvedVoice = Self.preferredSpeechVoice(identifier: configuredVoiceID)
        let rateMultiplier = window?.settings.double(for: .agentVoiceRate) ?? 1.0
        let resolvedRate = Self.speechRate(forMultiplier: rateMultiplier)

        // Keep the microphone unmuted so hardware AEC + VoiceEchoFilter allow instant barge-in.
        if let ttsPlayer, audioEngine?.isRunning == true {
            ttsPlayer.speak(
                clean,
                voice: resolvedVoice,
                rate: resolvedRate,
                using: synthesizer,
                onFallbackSpeak: { [weak self] fallbackText in
                    guard let self, self.phase == .speaking else { return }
                    let utterance = AVSpeechUtterance(string: fallbackText)
                    utterance.voice = resolvedVoice
                    utterance.rate = resolvedRate
                    self.synthesizer.speak(utterance)
                },
                onFinished: { [weak self] in
                    self?.handleSpeechFinished()
                }
            )
        } else {
            if synthesizer.isSpeaking {
                synthesizer.stopSpeaking(at: .immediate)
            }
            let utterance = AVSpeechUtterance(string: clean)
            utterance.voice = resolvedVoice
            utterance.rate = resolvedRate
            synthesizer.speak(utterance)
        }
    }

    /// Maps a user-facing speed multiplier (`0.5`...`2.0`, default `1.0`) onto `AVSpeechUtterance`'s
    /// rate range (`AVSpeechUtteranceMinimumSpeechRate`...`AVSpeechUtteranceMaximumSpeechRate`).
    nonisolated static func speechRate(forMultiplier multiplier: Double) -> Float {
        let clamped = min(max(multiplier, 0.5), 2.0)
        let defaultRate = Double(AVSpeechUtteranceDefaultSpeechRate)
        if clamped <= 1.0 {
            let minRate = Double(AVSpeechUtteranceMinimumSpeechRate)
            let t = (clamped - 0.5) / 0.5
            return Float(minRate + t * (defaultRate - minRate))
        } else {
            let maxRate = Double(AVSpeechUtteranceMaximumSpeechRate)
            let t = (clamped - 1.0) / 1.0
            return Float(defaultRate + t * (maxRate - defaultRate))
        }
    }

    /// Resolves the configured voice identifier, or falls back to the user's System Voice
    /// (preferring its installed Enhanced/Premium variant) when empty.
    nonisolated static func preferredSpeechVoice(identifier: String = "") -> AVSpeechSynthesisVoice? {
        let trimmed = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty, let explicit = AVSpeechSynthesisVoice(identifier: trimmed) {
            return explicit
        }
        let allVoices = AVSpeechSynthesisVoice.speechVoices()
        let systemID = NSSpeechSynthesizer.defaultVoice.rawValue
        if let exact = AVSpeechSynthesisVoice(identifier: systemID) {
            // If an Enhanced/Premium variant of the same voice name & language is installed, prefer it.
            let upgraded = allVoices
                .filter { $0.name == exact.name && $0.language == exact.language }
                .max { $0.quality.rawValue < $1.quality.rawValue }
            return upgraded ?? exact
        }
        let langPrefix = Locale.current.language.languageCode?.identifier ?? "en"
        return allVoices
            .filter { $0.language.hasPrefix(langPrefix) }
            .max { $0.quality.rawValue < $1.quality.rawValue }
    }

    private func handleSpeechFinished() {
        guard phase == .speaking else { return }
        guard !isSpeakingAudio else { return }
        phase = postSpeechPhase
    }
}

// MARK: - Chat Pane Voice UI

/// Compact toggle button placed in the chat composer to start or stop hands-free voice mode.
struct ChatVoiceToggleButton: View {
    @ObservedObject var voice: ChatVoiceController
    let chatID: SmartEntry.ID

    private var active: Bool { voice.isActive(for: chatID) }

    var body: some View {
        Button {
            voice.toggle(for: chatID)
        } label: {
            Image(systemName: active ? "waveform.circle.fill" : "waveform")
                .font(active ? .title2 : .body)
                .foregroundStyle(active ? Color.accentColor : Color.secondary)
        }
        .buttonStyle(.plain)
        .help(active ? "Stop Voice Mode (⌥⌘V)" : "Start Voice Mode (⌥⌘V)")
        .accessibilityLabel(active ? "Stop Voice Mode" : "Start Voice Mode")
    }
}

/// Live status and transcript bar shown above the composer while voice mode is active on this chat pane.
struct ChatVoiceBar: View {
    @ObservedObject var voice: ChatVoiceController
    let chatID: SmartEntry.ID

    var body: some View {
        if voice.isActive(for: chatID) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Circle()
                        .fill(statusColor)
                        .frame(width: 8, height: 8)
                    Text(statusText)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(isError ? .red : .primary)
                        .lineLimit(2)
                    if showLevelMeter {
                        VoiceLevelMeter(level: voice.micLevel, color: statusColor)
                    }
                    Spacer(minLength: 8)
                    if !voice.liveTranscript.isEmpty {
                        Button("Send") { voice.sendTranscriptNow() }
                            .buttonStyle(.borderless)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.tint)
                            .help("Send spoken message now")
                    }
                    if case .speaking = voice.phase {
                        Button("Skip") { voice.interruptSpeaking() }
                            .buttonStyle(.borderless)
                            .font(.caption.weight(.medium))
                            .help("Stop speaking and resume listening")
                    }
                    Button {
                        voice.toggleMute()
                    } label: {
                        Image(systemName: voice.isMuted ? "mic.slash.fill" : "mic.fill")
                            .foregroundStyle(voice.isMuted ? .orange : .secondary)
                    }
                    .buttonStyle(.plain)
                    .help(voice.isMuted ? "Unmute Microphone (⌥⌘M)" : "Mute Microphone (⌥⌘M)")
                    .accessibilityLabel(voice.isMuted ? "Unmute Microphone" : "Mute Microphone")
                    Button {
                        voice.stop()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("End Voice Mode")
                    .accessibilityLabel("End Voice Mode")
                }

                if !voice.liveTranscript.isEmpty {
                    Text(voice.liveTranscript)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color(nsColor: .controlBackgroundColor).opacity(0.6))
            .overlay(alignment: .top) { Divider() }
        }
    }

    private var isError: Bool {
        if case .error = voice.phase { return true }
        return false
    }

    private var statusText: String {
        if voice.isMuted, case .listening = voice.phase {
            return "Muted"
        }
        return voice.phase.statusLabel
    }

    private var showLevelMeter: Bool {
        guard !voice.isMuted else { return false }
        return switch voice.phase {
        case .listening, .awaitingApproval, .awaitingQuestion, .thinking, .speaking: true
        case .idle, .starting, .error: false
        }
    }

    private var statusColor: Color {
        if voice.isMuted, case .listening = voice.phase {
            return .orange
        }
        return switch voice.phase {
        case .idle, .starting: .secondary
        case .listening: .green
        case .thinking: .accentColor
        case .awaitingApproval, .awaitingQuestion: .orange
        case .speaking: .blue
        case .error: .red
        }
    }
}

/// Compact 5-bar live microphone level meter shown in `ChatVoiceBar`.
private struct VoiceLevelMeter: View {
    let level: Float
    let color: Color

    private static let weights: [CGFloat] = [0.45, 0.75, 1.0, 0.75, 0.45]

    var body: some View {
        HStack(alignment: .center, spacing: 2) {
            ForEach(0..<Self.weights.count, id: \.self) { idx in
                let scaled = max(0.18, min(1.0, CGFloat(level) * Self.weights[idx] + 0.14))
                Capsule()
                    .fill(color.opacity(level > 0.04 ? 0.85 : 0.3))
                    .frame(width: 2.5, height: 12 * scaled)
            }
        }
        .frame(height: 12)
        .animation(.linear(duration: 0.06), value: level)
        .accessibilityHidden(true)
    }
}
