import EditorCore
import SwiftUI

#if os(macOS)
private typealias CodeView = NSTextView
private typealias Edits = NSTextStorageEditActions
private typealias Surface = NSView
private typealias Ink = NSColor
private typealias Typeface = NSFont
#else
private typealias CodeView = UITextView
private typealias Edits = NSTextStorage.EditActions
private typealias Surface = UIView
private typealias Ink = UIColor
private typealias Typeface = UIFont
#endif

public struct TextKitLab: View {
    public static var enabled: Bool { UserDefaults.standard.string(forKey: "PreTextKit") != nil }
    @StateObject private var probe: Probe

    #if os(macOS)
    public init(baseline: @escaping (URL) -> (AnyObject, NSView, NSScrollView)) {
        _probe = StateObject(wrappedValue: Probe(baseline: baseline))
    }
    #else
    public init() { _probe = StateObject(wrappedValue: Probe()) }
    #endif

    public var body: some View {
        VStack {
            HStack {
                Text(probe.name)
                TextField("Find", text: $probe.query).frame(maxWidth: 160).onSubmit { probe.find(probe.query) }
                Button("Next") { probe.find(probe.query) }
                Button("Diagnostic") { probe.find("missing") }
                Button("Undo") { probe.code.undoManager?.undo() }
                Button("Resize") { probe.narrow.toggle() }
            }
            Text(probe.report).font(.caption.monospacedDigit()).textSelection(.enabled)
            Mounted(probe: probe).padding(.trailing, probe.narrow ? 240 : 0)
        }.padding()
    }
}

#if os(macOS)
private struct Mounted: NSViewRepresentable {
    let probe: Probe
    func makeNSView(context: Context) -> NSView { probe.mount() }
    func updateNSView(_ view: NSView, context: Context) {}
}
#else
private struct Mounted: UIViewRepresentable {
    let probe: Probe
    func makeUIView(context: Context) -> UIView { probe.mount() }
    func updateUIView(_ view: UIView, context: Context) {}
}
#endif

@MainActor
private final class Probe: NSObject, ObservableObject, @MainActor NSTextStorageDelegate {
    let name = UserDefaults.standard.string(forKey: "PreTextKit") ?? "small"
    @Published var query = "let"
    @Published var narrow = false
    @Published var report = "Opening…"
    var code: CodeView!
    private var lines = LineIndex()
    private let syntax = SyntaxHighlighter(language: SyntaxRegistry.builtIn.forFile(named: "sample.swift")!)
    private let gutter = Numbers()
    private let host = Surface()
    private var opened = 0.0
    private var colored = 0
    private var validations = 0
    private var furthestOffset = 0
    private var currentText: NSString { storage.mutableString }
    private var gutterFragments = 0
    #if os(macOS)
    private var frameLink: CADisplayLink?
    private var lastFrame = 0.0
    private var frameGaps = [Double]()
    #endif
    #if os(macOS)
    private var storage: NSTextStorage { code.textStorage! }
    #else
    private var storage: NSTextStorage { code.textStorage }
    #endif
    #if os(macOS)
    private let baseline: (URL) -> (AnyObject, NSView, NSScrollView)
    private var buffer: AnyObject?
    private var scroll = NSScrollView()
    init(baseline: @escaping (URL) -> (AnyObject, NSView, NSScrollView)) { self.baseline = baseline }
    private var selected: NSRange { code.selectedRange() }
    #else
    private var selected: NSRange { code.selectedRange }
    #endif

    func mount() -> Surface {
        do {
            let url = try TextKitSample.file(name)
            opened = CACurrentMediaTime()
            #if os(macOS)
            if UserDefaults.standard.bool(forKey: "PreBaseline") {
                let (owner, view, scroller) = baseline(url)
                buffer = owner
                scroll = scroller
                code = scroll.documentView as? CodeView
                attach(view, inset: 0)
                return host
            }
            code = CodeView(usingTextLayoutManager: true)
            code.isRichText = false
            code.allowsUndo = true
            code.isAutomaticQuoteSubstitutionEnabled = false
            code.isAutomaticDashSubstitutionEnabled = false
            code.isAutomaticSpellingCorrectionEnabled = false
            code.isVerticallyResizable = true
            code.autoresizingMask = [.width]
            code.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
            code.textContainer?.widthTracksTextView = true
            scroll.hasVerticalScroller = true
            scroll.documentView = code
            scroll.contentView.postsBoundsChangedNotifications = true
            NotificationCenter.default.addObserver(self, selector: #selector(refresh), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
            code.string = try String(contentsOf: url, encoding: .utf8)
            code.textColor = .textColor
            #else
            code = CodeView(usingTextLayoutManager: true)
            code.autocorrectionType = .no
            code.smartQuotesType = .no
            code.smartDashesType = .no
            code.delegate = self
            code.text = try String(contentsOf: url, encoding: .utf8)
            #endif
            code.font = .monospacedSystemFont(ofSize: 14, weight: .regular)
            lines = LineIndex(currentText)
            storage.delegate = self
            code.textLayoutManager?.renderingAttributesValidator = { [weak self] manager, fragment in
                self?.color(manager, fragment)
            }
            gutter.probe = self
            host.addSubview(gutter)
            gutter.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                gutter.leftAnchor.constraint(equalTo: host.leftAnchor),
                gutter.widthAnchor.constraint(equalToConstant: 64),
                gutter.topAnchor.constraint(equalTo: host.topAnchor),
                gutter.bottomAnchor.constraint(equalTo: host.bottomAnchor)
            ])
            #if os(macOS)
            attach(scroll, inset: 64)
            #else
            gutter.isOpaque = false
            attach(code, inset: 64)
            #endif
        } catch {
            DispatchQueue.main.async { self.report = error.localizedDescription }
        }
        return host
    }

    private func attach(_ view: Surface, inset: CGFloat) {
        host.addSubview(view)
        view.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            view.leftAnchor.constraint(equalTo: host.leftAnchor, constant: inset),
            view.rightAnchor.constraint(equalTo: host.rightAnchor),
            view.topAnchor.constraint(equalTo: host.topAnchor),
            view.bottomAnchor.constraint(equalTo: host.bottomAnchor)
        ])
        DispatchQueue.main.async { self.measure() }
    }

    func textStorage(_ textStorage: NSTextStorage, didProcessEditing mask: Edits,
                     range: NSRange, changeInLength delta: Int) {
        guard mask.contains(.editedCharacters) else { return }
        syntax.edited(at: range.location)
        lines.apply(editedRange: range, changeInLength: delta, in: currentText)
        refresh()
    }

    private func color(_ manager: NSTextLayoutManager, _ fragment: NSTextLayoutFragment) {
        validations += 1
        guard let content = manager.textContentManager else { return }
        let origin = content.documentRange.location
        let range = fragment.rangeInElement
        let start = content.offset(from: origin, to: range.location)
        let end = content.offset(from: origin, to: range.endLocation)
        guard end > start, end <= storage.length else { return }
        furthestOffset = max(furthestOffset, end)
        manager.removeRenderingAttribute(.foregroundColor, for: range)
        for token in syntax.highlight(currentText, range: NSRange(location: start, length: end-start)).tokens {
            guard let a = content.location(origin, offsetBy: token.range.location),
                  let b = content.location(a, offsetBy: token.range.length),
                  let span = NSTextRange(location: a, end: b) else { continue }
            let color: Ink = token.kind == .comment ? .secondaryLabelColor : token.kind == .string ? .systemRed : .systemPurple
            manager.addRenderingAttribute(.foregroundColor, value: color, for: span)
            colored += 1
        }
    }

    @objc func refresh() {
        #if os(macOS)
        gutter.needsDisplay = true
        #else
        gutter.setNeedsDisplay()
        #endif
    }

    func drawNumbers() {
        guard let manager = code.textLayoutManager, let content = manager.textContentManager,
              let visible = manager.textViewportLayoutController.viewportRange else { return }
        #if os(macOS)
        let top = code.textContainerOrigin.y - scroll.contentView.bounds.minY
        #else
        let top = code.textContainerInset.top - code.contentOffset.y
        #endif
        let text = currentText
        let origin = content.documentRange.location
        let end = content.offset(from: origin, to: visible.endLocation)
        // Stop at the viewport end: past it, fragments are unlaid and the walk would lay out and
        // color the whole document (5.8 s and 90 MiB on the 50,000-row sample).
        manager.enumerateTextLayoutFragments(from: visible.location, options: [.ensuresLayout]) { fragment in
            let start = content.offset(from: origin, to: fragment.rangeInElement.location)
            if start >= end { return false }
            self.gutterFragments += 1
            let y = top + fragment.layoutFragmentFrame.minY
            if y > self.gutter.bounds.height { return false }
            let number = self.lines.lineNumber(at: start)
            let line = self.lines.contentRange(forLine: number, in: text)
            let issue = text.range(of: "missing", range: line).location != NSNotFound
            let label = String(format: "%6d", number) as NSString
            label.draw(at: CGPoint(x: 4, y: y), withAttributes: [
                .font: Typeface.monospacedSystemFont(ofSize: 14, weight: .regular),
                .foregroundColor: issue ? Ink.systemRed : Ink.systemGray
            ])
            return true
        }
    }

    func find(_ query: String) {
        guard let range = TextKitSample.next(query, after: selected, in: currentText) else { return }
        #if os(macOS)
        code.window?.makeFirstResponder(code)
        code.setSelectedRange(range)
        #else
        code.becomeFirstResponder()
        code.selectedRange = range
        #endif
        code.scrollRangeToVisible(range)
        refresh()
    }

    private func flush() {
        refresh()
        #if os(macOS)
        host.layoutSubtreeIfNeeded()
        host.displayIfNeeded()
        #else
        host.layoutIfNeeded()
        CATransaction.flush()
        #endif
    }

    private func residentMiB() -> String {
        var info = mach_task_basic_info()
        var size = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / 4)
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(size)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &size)
            }
        }
        guard status == KERN_SUCCESS else { return "unavailable" }
        return String(info.resident_size / 1_048_576)
    }

    private func measure() {
        flush()
        let open = (CACurrentMediaTime() - opened) * 1000
        #if os(macOS)
        code.window?.makeFirstResponder(code)
        #else
        code.becomeFirstResponder()
        #endif
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(500))
            var trace = ["After opening: \(validations) validations, \(colored) colors, furthest UTF-16 offset \(furthestOffset)"]
            var typing = [Double]()
            var scrolling = [Double]()
            for _ in 0..<12 {
                let start = CACurrentMediaTime()
                #if os(macOS)
                code.insertText("x", replacementRange: selected)
                #else
                code.insertText("x")
                #endif
                flush()
                typing.append((CACurrentMediaTime() - start) * 1000)
                try? await Task.sleep(for: .milliseconds(30))
            }
            code.undoManager?.undo()
            flush()
            let undone = currentText.hasPrefix("let")
            trace.append("After edits and undo: \(validations) validations, \(colored) colors, furthest UTF-16 offset \(furthestOffset)")
            trace.append("Scroll step, synchronous validations, deferred validations, colors, furthest UTF-16 offset, request ms, excess pause ms, RSS before MiB, RSS after MiB")
            var longestDelay = 0.0
            let pauseMS = 30
            #if os(macOS)
            startFrames()
            #endif
            for i in 1...20 {
                gutterFragments = 0
                let rssBefore = residentMiB()
                let before = validations
                let previousColors = colored
                furthestOffset = 0
                let start = CACurrentMediaTime()
                let point = CGPoint(x: 0, y: i * 120)
                #if os(macOS)
                code.scroll(point)
                // Request the same visible text redraw on both Mac paths.
                code.setNeedsDisplay(code.visibleRect)
                #else
                code.setContentOffset(point, animated: false)
                #endif
                flush()
                let synchronous = validations
                let requestMS = (CACurrentMediaTime() - start) * 1000
                scrolling.append(requestMS)
                // Include time waiting to resume on the main actor after the requested sleep.
                let pauseStart = CACurrentMediaTime()
                try? await Task.sleep(for: .milliseconds(pauseMS))
                let excessMS = (CACurrentMediaTime() - pauseStart) * 1000 - Double(pauseMS)
                let rssAfter = residentMiB()
                longestDelay = max(longestDelay, excessMS)
                let times = String(format: "%.2f, %.2f", requestMS, excessMS)
                trace.append("\(i), \(synchronous - before), \(validations - synchronous), \(colored - previousColors), "
                             + "\(furthestOffset), \(times), \(rssBefore), \(rssAfter), gutter fragments \(gutterFragments)")
            }
            var frames = ""
            #if os(macOS)
            frameLink?.invalidate()
            let gaps = frameGaps.sorted()
            frames = String(format: " frames %d longest gap %.1f ms over 25 ms %d", gaps.count, gaps.last ?? 0, gaps.filter { $0 > 25 }.count)
            #endif
            let beforeFind = validations
            find("missing")
            flush()
            let engine = code.textLayoutManager == nil ? "TK1" : "TK2"
            let times = String(format: "open %.1f type %.1f request %.1f max delay %.1f ms", open, typing.sorted()[6], scrolling.sorted()[10], longestDelay)
            report = "\(engine) \(times)\(frames) final RSS \(residentMiB()) MiB undo \(undone) selection \(selected) colors \(colored)"
            trace.append("Find: \(validations - beforeFind) validations")
            let log = ([report] + trace).joined(separator: "\n")
            try? log.write(to: FileManager.default.temporaryDirectory.appending(path: "PreProbe.txt"), atomically: true, encoding: .utf8)
        }
    }

    #if os(macOS)
    private func startFrames() {
        frameGaps = []
        lastFrame = 0
        frameLink = code.displayLink(target: self, selector: #selector(frame(_:)))
        frameLink?.add(to: .main, forMode: .common)
    }

    @objc private func frame(_ link: CADisplayLink) {
        if lastFrame > 0 { frameGaps.append((link.timestamp - lastFrame) * 1000) }
        lastFrame = link.timestamp
    }
    #endif
}

#if os(iOS)
extension Probe: UITextViewDelegate {
    func scrollViewDidScroll(_ scrollView: UIScrollView) { refresh() }
}
private extension UIColor {
    static var secondaryLabelColor: UIColor { .secondaryLabel }
}
#endif

private final class Numbers: Surface {
    weak var probe: Probe?
    #if os(macOS)
    override var isFlipped: Bool { true }
    #endif
    override func draw(_ rect: CGRect) { probe?.drawNumbers() }
}
