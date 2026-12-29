import AppKit
import EditorCore
import PreHostClient
import PreHostUI
import SwiftTerm
import SwiftUI

/// One terminal's SwiftTerm view and PTY. The window model owns it for the session's lifetime,
/// so the view (and its scrollback) survives moving between panes, popups and the sidebar.
@MainActor
final class TerminalController: NSObject, ObservableObject, @preconcurrency LocalProcessTerminalViewDelegate, FindBarController {
    let id: SmartEntry.ID
    let view: PreTerminalView
    let findState = EditorFindState()
    let direct = DirectRunReview()
    var supportsUseSelectionForFind: Bool { true }
    let findDisplayName: String?
    /// The foreground job started or ended.
    var stateChanged: (TerminalSession.State) -> Void = { _ in }
    /// The shell or command exited on its own (`exit`, ⌃D, the command finished) or was
    /// killed; the exit code as a shell reports it.
    var exited: (Int32) -> Void = { _ in }
    /// Raw bytes received from the PTY (used by tasks to scan output for `path:line[:column]` links).
    var onDataReceived: ((ArraySlice<UInt8>) -> Void)? {
        didSet { view.onDataReceived = onDataReceived }
    }
    /// Called when the user clicks a detected `path:line[:column]` link in the terminal output.
    var onOpenLink: ((DetectedOutputLink) -> Void)? {
        didSet { view.onOpenLink = onOpenLink }
    }
    /// Called when the user ⌘-clicks a path in a host terminal.
    var onOpenHostPath: ((HostPathLink) -> Void)? {
        didSet { view.onOpenHostPath = onOpenHostPath }
    }
    private(set) var state: TerminalSession.State = .idle
    let started = Date()
    @Published private(set) var directory: URL?
    private(set) var shell = ""
    /// Set for a shell on a host; there's no process here then.
    private(set) var remote: RemoteTerminal?

    func configureLinks(workingDirectory: URL, pathMapping: OutputPathMapping? = nil, singleClick: Bool) {
        view.linkWorkingDirectory = workingDirectory
        view.linkPathMapping = pathMapping
        view.singleClickOpensLinks = singleClick
    }

    /// Feeds noninteractive pipe output (LF line endings) into the terminal view.
    func feedPipeOutput(_ data: Data) {
        guard !data.isEmpty else { return }
        var normalized = Data()
        normalized.reserveCapacity(data.count + 32)
        var prev: UInt8 = 0
        for byte in data {
            if byte == 0x0A && prev != 0x0D { normalized.append(0x0D) }
            normalized.append(byte)
            prev = byte
        }
        view.receive(normalized, isReplay: false)
    }

    func refreshDirectory() {
        guard shellPid > 0 else { return }
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout.size(ofValue: info))
        guard proc_pidinfo(shellPid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return }
        let path = withUnsafeBytes(of: &info.pvi_cdir.vip_path) {
            String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self)
        }
        if !path.isEmpty {
            let next = URL(fileURLWithPath: path)
            if directory?.path != next.path { directory = next }
        }
    }

    private var poll: Timer?
    private var shellPid: pid_t = 0
    private var isClosing = false
    private var isStopping = false
    private var deferredFindRefreshTask: Task<Void, Never>?

    init(id: SmartEntry.ID, title: String) {
        self.id = id
        self.findDisplayName = title
        view = PreTerminalView(frame: NSRect(x: 0, y: 0, width: 640, height: 400))
        super.init()
        view.processDelegate = self
        view.sessionID = id
        view.setAccessibilityLabel("Terminal \(title)")
        view.setAccessibilityRoleDescription("terminal")
        view.onOutputReceived = { [weak self] in
            self?.scheduleFindRefresh()
        }
    }

    /// `pollsForeground`: interactive shells report busy while a job holds the foreground;
    /// a command or task terminal is busy until it exits, so it skips the poll.
    func start(_ launch: TerminalLaunch, pollsForeground: Bool = true) {
        if let root = direct.window?.mainFolder {
            Task { [weak self] in
                let comparison = await DirectComparison.begin(root: root)
                guard let self, !isClosing else { return }
                guard !isStopping else { exited(130); return }
                direct.comparison = comparison
                launchProcess(launch, pollsForeground: pollsForeground)
            }
        } else {
            launchProcess(launch, pollsForeground: pollsForeground)
        }
    }

    private func launchProcess(_ launch: TerminalLaunch, pollsForeground: Bool) {
        view.startProcess(executable: launch.executable, args: launch.arguments,
                          environment: launch.environment, execName: launch.execName,
                          currentDirectory: launch.workingDirectory)
        shellPid = view.process.shellPid
        shell = launch.executable
        directory = URL(fileURLWithPath: launch.workingDirectory)
        // A PTY has no event for "a job took the foreground"; Terminal polls the same way.
        poll = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshDirectory()
                if pollsForeground { self?.refreshState() }
            }
        }
    }

    /// Shows a shell that runs on a host. It attaches once the view is on screen and has its size.
    func start(on remote: RemoteTerminal) {
        self.remote = remote
        view.remote = remote
        view.onFirstShown = { [weak remote] in if remote?.state == .detached { remote?.attach() } }
        remote.onOutput = { [weak self] in self?.view.receive($0, isReplay: $1) }
        remote.onReplay = { [weak self] columns, rows, body in
            self?.view.replay(columns: columns, rows: rows, body)
        }
        remote.onReset = { [weak self] in
            self?.view.getTerminal().resetToInitialState()
            self?.clearScrollback()
        }
        remote.onStateChange = { [weak self, weak remote] in
            guard let self, let remote, !isClosing else { return }
            let next: TerminalSession.State = remote.terminal?.foreground != nil && !remote.isOver ? .busy : .idle
            if next != state {
                state = next
                stateChanged(next)
            }
            // Not within the change itself: listeners close this.
            if case .ended(let outcome) = remote.state { DispatchQueue.main.async { self.exited(TerminalExit.code(outcome)) } }
        }
    }

    private func refreshState() {
        let fd = view.process.childfd
        guard fd >= 0, shellPid > 0 else { return }
        let next = TerminalSession.State.from(foregroundGroup: tcgetpgrp(fd), shellPid: shellPid)
        guard next != state else { return }
        state = next
        stateChanged(next)
    }

    /// Stops a running task's process group (`SIGTERM` then `SIGKILL` after grace period),
    /// keeping the terminal view and its scrollback visible. Checks `kill(-pid, 0)` so child
    /// jobs that outlive the parent or trap `SIGTERM` are still terminated.
    func stop() {
        guard !isClosing, !isStopping else { return }
        isStopping = true
        poll?.invalidate()
        poll = nil
        let pid = shellPid
        let fd = view.process.childfd
        let foreground = fd >= 0 ? tcgetpgrp(fd) : -1
        guard pid > 0 else { return }
        if foreground > 0, foreground != pid { kill(-foreground, SIGTERM) }
        kill(-pid, SIGTERM)
        kill(pid, SIGTERM)
        DispatchQueue.global(qos: .utility).async {
            for _ in 0..<15 {
                let parentAlive = kill(pid, 0) == 0 || errno != ESRCH
                let groupAlive = kill(-pid, 0) == 0 || errno != ESRCH
                let fgAlive = foreground > 0 && foreground != pid && (kill(-foreground, 0) == 0 || errno != ESRCH)
                if !parentAlive && !groupAlive && !fgAlive { return }
                usleep(100_000)
            }
            if foreground > 0, foreground != pid { kill(-foreground, SIGKILL) }
            kill(-pid, SIGKILL)
            kill(pid, SIGKILL)
        }
    }

    /// Hangs up the shell and its foreground job, as closing a Terminal window does, then
    /// kills whatever is left (including stubborn child jobs in the process group) and reaps
    /// the shell off the main thread.
    func close() {
        guard !isClosing else { return }
        isClosing = true
        poll?.invalidate()
        poll = nil
        deferredFindRefreshTask?.cancel()
        deferredFindRefreshTask = nil
        remote?.detach()
        let pid = shellPid
        let fd = view.process.childfd
        let foreground = fd >= 0 ? tcgetpgrp(fd) : -1
        if foreground > 0, foreground != pid { kill(-foreground, SIGHUP); kill(-foreground, SIGTERM) }
        if pid > 0 { kill(-pid, SIGHUP); kill(-pid, SIGTERM); kill(pid, SIGHUP) }
        view.processDelegate = nil
        view.onDataReceived = nil
        view.onOutputReceived = nil
        view.onOpenLink = nil
        if view.process.running { view.process.terminate() }
        guard pid > 0 else { return }
        let parentExists = kill(pid, 0) == 0 || errno != ESRCH
        let groupExists = kill(-pid, 0) == 0 || errno != ESRCH
        guard parentExists || groupExists else { return }
        Task.detached(priority: .utility) {
            var status: Int32 = 0
            var reaped = !parentExists
            for _ in 0..<20 {
                if !reaped, waitpid(pid, &status, WNOHANG) != 0 { reaped = true }
                let groupAlive = kill(-pid, 0) == 0 || errno != ESRCH
                let fgAlive = foreground > 0 && foreground != pid && (kill(-foreground, 0) == 0 || errno != ESRCH)
                if reaped && !groupAlive && !fgAlive { return }
                usleep(100_000)
            }
            if foreground > 0, foreground != pid { kill(-foreground, SIGKILL) }
            kill(-pid, SIGKILL)
            kill(pid, SIGKILL)
            if !reaped { waitpid(pid, &status, 0) }
        }
    }

    /// Edit › Clear Screen (⌘K, as in Terminal): drops the scrollback and clears the screen.
    /// At a prompt the shell redraws it (⌃L keeps what was typed); a running program gets a
    /// cleared screen locally, as Terminal does, and redraws on its next update.
    func clearScreen() {
        let terminal = view.getTerminal()
        terminal.clearScrollback()
        if state == .idle, view.takesInput {
            view.send([0x0c])
        } else {
            view.feed(text: "\u{1b}[H\u{1b}[2J")
        }
        refreshFindAfterClear()
    }

    /// Edit › Clear Scrollback (⌥⌘K): keeps the screen, drops the lines above it.
    func clearScrollback() {
        view.getTerminal().clearScrollback()
        view.needsDisplay = true
        refreshFindAfterClear()
    }

    private func refreshFindAfterClear() {
        guard findState.isPresented else { return }
        view.clearSearch()
        if !findState.queryText.isEmpty {
            updateFindMatches(jumpToNearest: false)
            scheduleFindRefresh()
        }
    }

    private func scheduleFindRefresh() {
        guard findState.isPresented, !findState.queryText.isEmpty else { return }
        guard deferredFindRefreshTask == nil else { return }
        deferredFindRefreshTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard let self else { return }
            self.deferredFindRefreshTask = nil
            guard !Task.isCancelled, self.findState.isPresented, !self.findState.queryText.isEmpty else { return }
            self.view.invalidateSearchCache()
            self.updateFindMatches(jumpToNearest: false)
        }
    }

    // MARK: In-Page Find (`FindBarController`)

    private static let terminalFindLimit = 1_000

    private var terminalSearchOptions: SwiftTerm.SearchOptions {
        SwiftTerm.SearchOptions(
            caseSensitive: findState.isCaseSensitive,
            regex: findState.isRegex,
            wholeWord: findState.isWholeWord
        )
    }

    private func validateRegexIfNeeded(_ pattern: String) -> String? {
        guard findState.isRegex, !pattern.isEmpty else { return nil }
        var opts: NSRegularExpression.Options = [.anchorsMatchLines]
        if !findState.isCaseSensitive { opts.insert(.caseInsensitive) }
        do {
            _ = try NSRegularExpression(pattern: pattern, options: opts)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    func presentFind(query: String? = nil) {
        let wasPresented = findState.isPresented
        let wasFindFocused = findState.isFindFieldFocused(view.window?.firstResponder)

        if let query {
            findState.queryText = query
            FindPasteboard.write(query)
        } else if let selected = view.selectedText, !selected.contains("\n"), !selected.contains("\r"),
                  (!wasPresented || !wasFindFocused) {
            findState.queryText = selected
            FindPasteboard.write(selected)
        } else if !wasPresented, findState.queryText.isEmpty, let shared = FindPasteboard.read(), !shared.isEmpty {
            findState.queryText = shared
        }

        findState.isPresented = true
        updateFindMatches(jumpToNearest: !wasPresented || query != nil)
        findState.findFocusRequest += 1
    }

    func findQueryChanged() {
        FindPasteboard.write(findState.queryText)
        updateFindMatches(jumpToNearest: true)
    }

    func updateFindMatches(jumpToNearest: Bool) {
        let pattern = findState.queryText
        guard !pattern.isEmpty else {
            view.clearSearch()
            findState.updateMatchCount(0, wasTruncated: false, activeIndex: nil, error: nil)
            return
        }
        if let regexError = validateRegexIfNeeded(pattern) {
            view.clearSearch()
            findState.updateMatchCount(0, wasTruncated: false, activeIndex: nil, error: regexError)
            return
        }
        let options = terminalSearchOptions
        if jumpToNearest {
            view.clearSearch()
            _ = view.findNext(pattern, options: options, scrollToResult: true)
        } else {
            view.invalidateSearchCache()
        }
        let summary = view.searchMatchSummary(pattern, options: options, limit: Self.terminalFindLimit)
        findState.updateMatchCount(
            summary.total,
            wasTruncated: summary.total >= Self.terminalFindLimit,
            activeIndex: summary.index > 0 ? summary.index - 1 : nil,
            error: nil
        )
    }

    func findNext() { stepFind(forward: true) }
    func findPrevious() { stepFind(forward: false) }

    private func stepFind(forward: Bool) {
        if findState.queryText.isEmpty, let shared = FindPasteboard.read(), !shared.isEmpty {
            findState.queryText = shared
        }
        guard !findState.queryText.isEmpty else {
            presentFind(query: nil)
            return
        }
        let pattern = findState.queryText
        if let regexError = validateRegexIfNeeded(pattern) {
            view.clearSearch()
            findState.updateMatchCount(0, wasTruncated: false, activeIndex: nil, error: regexError)
            NSSound.beep()
            return
        }
        let options = terminalSearchOptions
        view.invalidateSearchCache()
        let found = forward
            ? view.findNext(pattern, options: options, scrollToResult: true)
            : view.findPrevious(pattern, options: options, scrollToResult: true)
        let summary = view.searchMatchSummary(pattern, options: options, limit: Self.terminalFindLimit)
        findState.updateMatchCount(
            summary.total,
            wasTruncated: summary.total >= Self.terminalFindLimit,
            activeIndex: summary.index > 0 ? summary.index - 1 : nil,
            error: nil
        )
        if !found { NSSound.beep() }
    }

    func useSelectionForFind() {
        guard let selected = view.selectedText, !selected.isEmpty else {
            NSSound.beep()
            return
        }
        findState.queryText = selected
        FindPasteboard.write(selected)
        updateFindMatches(jumpToNearest: false)
    }

    func closeFind() {
        deferredFindRefreshTask?.cancel()
        deferredFindRefreshTask = nil
        guard findState.isPresented else { return }
        findState.isPresented = false
        view.clearSearch()
        if let window = view.window {
            window.makeFirstResponder(view)
        }
    }

    func countMatchesForUnifiedInput(pattern: String) -> DocumentMatchCount? {
        guard !pattern.isEmpty else { return DocumentMatchCount(count: 0) }
        if validateRegexIfNeeded(pattern) != nil { return nil }
        let summary = view.searchMatchSummary(pattern, options: terminalSearchOptions, limit: Self.terminalFindLimit)
        return DocumentMatchCount(count: summary.total, wasTruncated: summary.total >= Self.terminalFindLimit)
    }

    // MARK: LocalProcessTerminalViewDelegate

    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}
    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

    func processTerminated(source: TerminalView, exitCode: Int32?) {
        poll?.invalidate()
        poll = nil
        guard !isClosing else { return }
        shellPid = 0
        direct.finish()
        exited(TerminalExit.code(waitStatus: exitCode ?? 0))
    }
}

/// SwiftTerm's view with Pre's appearance: the system text colors and monospaced font,
/// following light and dark mode, plus raw output streaming and `path:line[:column]` link clicks.
final class PreTerminalView: LocalProcessTerminalView {
    var sessionID: SmartEntry.ID?
    var onDataReceived: ((ArraySlice<UInt8>) -> Void)?
    /// Internal hook for `TerminalController` to refresh open in-page Find when output arrives.
    var onOutputReceived: (() -> Void)?
    var onOpenLink: ((DetectedOutputLink) -> Void)?
    /// Set for a shell on a host, whose paths mean nothing here.
    var onOpenHostPath: ((HostPathLink) -> Void)?
    var linkWorkingDirectory: URL?
    var linkPathMapping: OutputPathMapping?
    /// The selection started, changed or cleared (chat suggestions follow it).
    var onSelectionChanged: (() -> Void)?

    /// The selected text, or nil when nothing but whitespace is selected.
    var selectedText: String? {
        guard selection.active else { return nil }
        let text = selection.getSelectedText()
        return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text
    }

    var remote: RemoteTerminal?
    /// The view is in a window at its real size.
    var onFirstShown: (() -> Void)?
    private var isFeeding = false, isReplaying = false

    /// Its shell can be typed to.
    var takesInput: Bool { remote.map { $0.state == .attached } ?? process.running }

    func receive(_ data: Data, isReplay: Bool) {
        isFeeding = true
        isReplaying = isReplay
        dataReceived(slice: ArraySlice(data))
        isFeeding = false
        isReplaying = false
    }

    /// Feeds replayed output at the dimensions the remote PTY had when it was produced, then
    /// restores the view's current dimensions so line-width-sensitive sequences (such as zsh's
    /// PROMPT_SP partial-line marker) don't wrap onto a stray line in a narrower pane.
    func replay(columns: Int, rows: Int, _ body: () -> Void) {
        let terminal = getTerminal()
        let saved = (terminal.cols, terminal.rows)
        let resized = columns > 0 && rows > 0 && (columns != saved.0 || rows != saved.1)
        if resized { terminal.resize(cols: columns, rows: rows) }
        body()
        if resized {
            terminal.resize(cols: saved.0, rows: saved.1)
            needsDisplay = true
        }
    }

    override func send(source: TerminalView, data: ArraySlice<UInt8>) {
        guard let remote else { return super.send(source: source, data: data) }
        // While output is fed in, this is the emulator answering a query in it. The answer to an
        // old one would arrive as typing, and nobody typed what can't be sent.
        if isFeeding, isReplaying || remote.state != .attached { return }
        remote.send(Data(data))
    }

    override func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        guard let remote else { return super.sizeChanged(source: source, newCols: newCols, newRows: newRows) }
        remote.resize(columns: newCols, rows: newRows)
    }

    /// A program on a host never reads this Mac's clipboard, and old output never replaces it.
    override func clipboardRead(source: TerminalView) -> Data? { remote == nil ? super.clipboardRead(source: source) : nil }
    override func clipboardCopy(source: TerminalView, content: Data) {
        if !isReplaying { super.clipboardCopy(source: source, content: content) }
    }

    override func layout() {
        super.layout()
        guard let remote, let onFirstShown, window != nil, bounds.width > 0 else { return }
        remote.resize(columns: getTerminal().cols, rows: getTerminal().rows)
        self.onFirstShown = nil
        DispatchQueue.main.async { onFirstShown() }
    }

    override func selectionChanged(source: Terminal) {
        super.selectionChanged(source: source)
        onSelectionChanged?()
    }
    /// True in task/build views so plain single clicks open file:line links; false in interactive
    /// shells where ⌘-click opens file:line links without interfering with normal selection.
    var singleClickOpensLinks = false

    private var linkPressPoint: NSPoint?
    private var linkDragged = false
    private var isHoveringLink = false
    nonisolated(unsafe) private var mouseMoveMonitor: Any?

    deinit {
        if let mouseMoveMonitor { NSEvent.removeMonitor(mouseMoveMonitor) }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let mouseMoveMonitor {
            NSEvent.removeMonitor(mouseMoveMonitor)
            self.mouseMoveMonitor = nil
        }
        guard window != nil else { return }
        mouseMoveMonitor = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { [weak self] event in
            MainActor.assumeIsolated {
                self?.updateLinkHoverCursor(for: event)
            }
            return event
        }
    }

    override var scrollerClass: NSScroller.Type { SlimTerminalScroller.self }

    override init(frame: CGRect) {
        super.init(frame: frame)
        font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        optionAsMetaKey = false
        // A standalone overlay scroller never fades its knob in (that is NSScrollView's job), so
        // use the always-visible style and hide it while there is nothing to scroll.
        scrollerStyle = .legacy
        hidesScrollerUntilScrollable = true
        applyAppearance()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func dataReceived(slice: ArraySlice<UInt8>) {
        super.dataReceived(slice: slice)
        onDataReceived?(slice)
        onOutputReceived?()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyAppearance()
    }

    private func applyAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            nativeBackgroundColor = NSColor.textBackgroundColor.usingColorSpace(.sRGB) ?? .textBackgroundColor
            nativeForegroundColor = NSColor.textColor.usingColorSpace(.sRGB) ?? .textColor
            caretColor = NSColor.controlAccentColor.usingColorSpace(.sRGB) ?? .controlAccentColor
            selectedTextBackgroundColor = NSColor.selectedTextBackgroundColor.usingColorSpace(.sRGB) ?? .selectedTextBackgroundColor
        }
        needsDisplay = true
    }

    // MARK: Clickable path:line[:column] links

    override func mouseDown(with event: NSEvent) {
        linkPressPoint = convert(event.locationInWindow, from: nil)
        linkDragged = false
        super.mouseDown(with: event)
    }

    override func mouseDragged(with event: NSEvent) {
        if let start = linkPressPoint {
            let now = convert(event.locationInWindow, from: nil)
            if hypot(now.x - start.x, now.y - start.y) > 3 {
                linkDragged = true
            }
        }
        super.mouseDragged(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        let shouldCheckLink = !linkDragged && event.clickCount == 1
            && (singleClickOpensLinks || event.modifierFlags.contains(.command))
        linkPressPoint = nil
        linkDragged = false
        if shouldCheckLink, let link = detectedLink(at: event) {
            onOpenLink?(link)
            return
        }
        if shouldCheckLink, let link = hostLink(at: event) {
            onOpenHostPath?(link)
            return
        }
        super.mouseUp(with: event)
    }

    /// A `file:` link from a host names a file there, never one on this Mac.
    override func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
        guard remote != nil else { return super.requestOpenLink(source: source, link: link, params: params) }
        guard let url = URL(string: link), let scheme = url.scheme?.lowercased() else { return }
        if scheme == "file" {
            onOpenHostPath?(HostPathLink(path: url.path))
        } else if ["http", "https", "mailto"].contains(scheme) {
            super.requestOpenLink(source: source, link: link, params: params)
        }
    }

    // MARK: Context menu

    /// Right-click (or Control-click) in a terminal or task view: open a detected link, the
    /// clipboard, clearing, the session's run controls and chat context.
    override func menu(for event: NSEvent) -> NSMenu? {
        guard let id = sessionID,
              let model = WorkspaceRegistry.shared.windows.first(where: { $0.window === window }) else {
            return super.menu(for: event)
        }
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.allowsContextMenuPlugIns = false
        let selected = selectedText ?? ""
        let hasSelection = !selected.isEmpty
        let run = model.taskRuns.run(id)
        let session = model.terminals.session(id)
        let processRunning = takesInput

        if let link = detectedLink(at: event) {
            let column = link.column.map { ":\($0)" } ?? ""
            menu.addItem(ActionMenuItem("Open \(link.fileURL.lastPathComponent):\(link.line)\(column)") { [weak self] in
                self?.onOpenLink?(link)
            })
            menu.addItem(.separator())
        } else if let link = hostLink(at: event) {
            menu.addItem(ActionMenuItem("Open \(link.name)") { [weak self] in self?.onOpenHostPath?(link) })
            menu.addItem(.separator())
        }

        menu.addItem(ActionMenuItem("Copy", key: "c", enabled: hasSelection) { [weak self] in self?.copy(self as Any) })
        menu.addItem(ActionMenuItem("Paste", key: "v",
                                    enabled: processRunning && NSPasteboard.general.string(forType: .string) != nil) {
            [weak self] in self?.paste(self as Any)
        })
        menu.addItem(ActionMenuItem("Select All", key: "a") { [weak self] in self?.selectAll(nil) })
        menu.addItem(.separator())
        let controller = model.terminalControllers[id] ?? model.taskControllers[id]
        menu.addItem(ActionMenuItem("Clear Screen") { controller?.clearScreen() })
        menu.addItem(ActionMenuItem("Clear Scrollback") { controller?.clearScrollback() })

        if let run {
            menu.addItem(.separator())
            if run.isRunning {
                menu.addItem(ActionMenuItem("Stop Task") { model.stopTaskRun(id) })
            } else {
                menu.addItem(ActionMenuItem(run.place.title("Rerun Task")) { model.rerunTaskRun(id) })
            }
            if run.problemCount > 0 {
                menu.addItem(ActionMenuItem("Show Problems") { model.showProblems() })
            }
            if let task = model.configuredTask(for: id) {
                menu.addItem(ActionMenuItem("Edit Task…") {
                    model.showTasksEditor(scope: task.source, selectingLabel: task.label)
                })
            }
        } else if let session {
            menu.addItem(.separator())
            if session.command != nil, !session.isRunning {
                menu.addItem(ActionMenuItem("Rerun") { model.rerunTerminal(id) })
            }
            if let record = session.host {
                let remotePath = controller?.remote?.terminal?.directory ?? record.path
                switch record.place {
                case .hostFolder:
                    menu.addItem(ActionMenuItem("New Terminal Here") {
                        model.openHostDirectoryTerminal(hostID: record.hostID, directory: remotePath)
                    })
                case .syncedFolder, .worktree:
                    menu.addItem(ActionMenuItem("New Terminal on \(record.placeTitle)") {
                        model.newRemoteTerminal(on: record.hostID, hostName: record.hostName, worktree: record.worktree)
                    })
                }
                menu.addItem(ActionMenuItem("Copy Remote Path") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(remotePath, forType: .string)
                })
            } else {
                controller?.refreshDirectory()
                let directory = controller?.directory ?? session.workingDirectory
                menu.addItem(ActionMenuItem("New Terminal Here") { model.newTerminal(in: directory) })
                menu.addItem(ActionMenuItem(EditorCommand.openContainingFolder.descriptor.title) { model.openContainingFolder(directory) })
                menu.addItem(ActionMenuItem("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([directory]) })
            }
        }

        if let entry = model.entry(id: id) {
            menu.addItem(.separator())
            let context: () -> ChatAttachment? = hasSelection
                ? { model.outputSelectionChatContext(entry, text: selected) }
                : { model.outputChatContext(entry) }
            menu.addItem(ActionMenuItem(hasSelection ? "New Chat with Selection" : "New Chat with Output") {
                if let attachment = context() { model.newChat(attachments: [attachment]) }
            })
            let attach: (SmartEntry.ID?) -> Void = { id in
                if let attachment = context() { model.addChatContext(attachment, to: id) }
            }
            let add: NSMenuItem
            switch model.addToChatTarget {
            case .chat(let id):
                add = ActionMenuItem("Add to Chat") { attach(id) }
            case .choose(let chats, let offerNew):
                add = NSMenuItem(title: "Add to Chat", action: nil, keyEquivalent: "")
                let targets = NSMenu()
                for chat in chats {
                    let chatID = chat.id
                    targets.addItem(ActionMenuItem(chat.title) { attach(chatID) })
                }
                if offerNew {
                    targets.addItem(.separator())
                    targets.addItem(ActionMenuItem("New Chat") { attach(nil) })
                }
                add.submenu = targets
            }
            menu.addItem(add)
        }
        return menu
    }

    private func updateLinkHoverCursor(for event: NSEvent) {
        guard let window, event.window === window, onOpenLink != nil || onOpenHostPath != nil else {
            if isHoveringLink {
                NSCursor.iBeam.set()
                isHoveringLink = false
            }
            return
        }
        let point = convert(event.locationInWindow, from: nil)
        guard bounds.contains(point) else {
            if isHoveringLink {
                NSCursor.iBeam.set()
                isHoveringLink = false
            }
            return
        }
        let active = singleClickOpensLinks || event.modifierFlags.contains(.command)
        let hovering = active && (detectedLink(at: event) != nil || hostLink(at: event) != nil)
        if hovering {
            NSCursor.pointingHand.set()
            isHoveringLink = true
        } else if isHoveringLink {
            NSCursor.iBeam.set()
            isHoveringLink = false
        }
    }

    private func detectedLink(at event: NSEvent) -> DetectedOutputLink? {
        guard onOpenLink != nil, let workingDirectory = linkWorkingDirectory, let cell = cell(at: event),
              let (line, column) = getTerminal().wrappedLine(atBufferRow: cell.row, column: cell.column) else {
            return nil
        }
        return OutputLinkDetector.link(atColumn: column, in: line, workingDirectory: workingDirectory, pathMapping: linkPathMapping)
    }

    private func hostLink(at event: NSEvent) -> HostPathLink? {
        guard onOpenHostPath != nil, let cell = cell(at: event) else { return nil }
        let terminal: Terminal = getTerminal()
        // A program's own hyperlink (`ls --hyperlink`) says where it leads; its text may not. SwiftTerm opens web links.
        if let explicit = terminal.explicitLink(atBufferRow: cell.row, column: cell.column) {
            return URL(string: explicit).flatMap { $0.isFileURL ? HostPathLink(path: $0.path) : nil }
        }
        guard let (line, column) = terminal.wrappedLine(atBufferRow: cell.row, column: cell.column) else { return nil }
        return HostPathLink.link(atColumn: column, in: line)
    }

    /// The cell under the pointer, by its row in the lines still kept.
    private func cell(at event: NSEvent) -> (row: Int, column: Int)? {
        let terminal: Terminal = getTerminal()
        let point = convert(event.locationInWindow, from: nil)
        guard bounds.contains(point) else { return nil }
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let cellW: CGFloat
        let cellH: CGFloat
        if let px = cellSizeInPixels(source: terminal), px.width > 0, px.height > 0, scale > 0 {
            cellW = CGFloat(px.width) / scale
            cellH = CGFloat(px.height) / scale
        } else {
            guard terminal.cols > 0, terminal.rows > 0 else { return nil }
            cellW = bounds.width / CGFloat(terminal.cols)
            cellH = bounds.height / CGFloat(terminal.rows)
        }
        guard cellW > 0, cellH > 0 else { return nil }
        let col = min(max(0, Int(point.x / cellW)), max(0, terminal.cols - 1))
        let viewRow = min(max(0, Int((bounds.height - point.y) / cellH)), max(0, terminal.rows - 1))
        return (terminal.getTopVisibleRow() + viewRow, col)
    }
}

/// Wraps `TerminalHostView` with `EditorFindBar` when Find in Page is open.
struct SearchableTerminalView: View {
    let controller: TerminalController
    var title: String = "Find in Terminal"
    @ObservedObject var findState: EditorFindState

    init(controller: TerminalController, title: String = "Find in Terminal") {
        self.controller = controller
        self.title = title
        self.findState = controller.findState
    }

    var body: some View {
        VStack(spacing: 0) {
            if let remote = controller.remote {
                HostTerminalBar(remote)
            }
            if findState.isPresented {
                EditorFindBar(buffer: controller, state: findState, title: title)
                Divider()
            }
            TerminalHostView(controller: controller)
                .id(ObjectIdentifier(controller))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// Hosts a terminal's view inside a pane or popup card without recreating it.
struct TerminalHostView: NSViewRepresentable {
    let controller: TerminalController
    @Environment(\.isOccludedByPopup) private var isOccluded

    func makeNSView(context: Context) -> NSView {
        // A margin so text doesn't sit against the pane border.
        let view = FillView(content: controller.view, insets: NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 0))
        view.isOccluded = isOccluded
        return view
    }

    func updateNSView(_ container: NSView, context: Context) {
        (container as? FillView)?.isOccluded = isOccluded
    }
}

/// A slim always-visible scroller for terminal and task output: no slot, a narrow rounded knob
/// that darkens while hovered or dragged.
final class SlimTerminalScroller: NSScroller {
    override class func scrollerWidth(for controlSize: NSControl.ControlSize, scrollerStyle: NSScroller.Style) -> CGFloat { 14 }
    override class var isCompatibleWithOverlayScrollers: Bool { false }

    private var isHovered = false { didSet { if oldValue != isHovered { needsDisplay = true } } }
    private var isTracking = false
    private var hoverArea: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }

    override func mouseDown(with event: NSEvent) {
        isTracking = true
        needsDisplay = true
        super.mouseDown(with: event)  // tracks the drag until mouse up
        isTracking = false
        isHovered = bounds.contains(convert(window?.mouseLocationOutsideOfEventStream ?? .zero, from: nil))
        needsDisplay = true
    }

    override var isOpaque: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        // Clear first: the knob changes width on hover, and leftover pixels from the wider knob
        // showed as a cut-off edge.
        NSColor.clear.set()
        dirtyRect.fill(using: .copy)
        guard isEnabled, knobProportion < 1 else { return }
        drawKnob()
    }

    override func drawKnobSlot(in slotRect: NSRect, highlight flag: Bool) {}

    override func drawKnob() {
        let knob = rect(for: .knob)
        guard !knob.isEmpty else { return }
        // Matches the system overlay knob (Terminal.app): 6 pt, about 10 pt while hovered.
        let width: CGFloat = isHovered || isTracking ? 10 : 6
        // Hug the right edge; the terminal has no right inset, so this sits near the card border.
        let rect = NSRect(x: bounds.maxX - 3 - width, y: knob.minY + 2, width: width, height: max(width, knob.height - 4))
        let color: NSColor = isHovered || isTracking ? .secondaryLabelColor : .tertiaryLabelColor
        color.setFill()
        NSBezierPath(roundedRect: rect, xRadius: width / 2, yRadius: width / 2).fill()
    }
}

/// A menu item that runs a closure, for menus built in code.
final class ActionMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(_ title: String, key: String = "", enabled: Bool = true, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(runHandler), keyEquivalent: key)
        target = self
        isEnabled = enabled
    }

    required init(coder: NSCoder) { fatalError() }

    @objc private func runHandler() { handler() }
}
