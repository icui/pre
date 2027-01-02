#if os(iOS)
import Combine
import EditorCore
import GameController
import PreCore
import PreHostClient
import PreHostUI
import PreWorkspaceUI
import SwiftTerm
import SwiftUI
import UIKit
#if canImport(PreGit)
import PreGit
#endif

/// One host shell on iPad: the shared session (`RemoteTerminal`) and SwiftTerm's view, which
/// keeps its scrollback while it moves between panes and popups.
@MainActor
final class IPadTerminal: NSObject, @preconcurrency TerminalViewDelegate, TerminalFindSource {
    let findState = EditorFindState()
    var findRefresh: Task<Void, Never>?
    let remote: RemoteTerminal
    let view: IPadTerminalView
    let started = Date()
    var onUserInput: (() -> Void)?
    /// The pane being closed while the shell ends. Whichever learns of the end first closes it.
    var closing: IPadModel.ClosingPane?
    var onOpenPath: ((HostPathLink) -> Void)?
    private var isFeeding = false, isReplaying = false

    init(_ remote: RemoteTerminal, title: String) {
        self.remote = remote
        view = IPadTerminalView(frame: CGRect(x: 0, y: 0, width: 640, height: 400), font: .monospacedSystemFont(ofSize: 13, weight: .regular))
        super.init()
        view.terminalDelegate = self
        view.accessibilityLabel = "Terminal \(title)"
        view.onFirstShown = { [weak self] in
            guard let self else { return }
            remote.resize(columns: view.getTerminal().cols, rows: view.getTerminal().rows)
            if remote.state == .detached { remote.attach() }
        }
        view.tapHandler = { [weak self] point in
            guard let self else { return false }
            // SwiftTerm opens a program's own hyperlink only under a pointer, not for a finger.
            if let explicit = view.explicitLink(at: point) {
                requestOpenLink(source: view, link: explicit, params: [:])
                return true
            }
            guard let onOpenPath, let link = view.pathLink(at: point), link.isCertain else { return false }
            onOpenPath(link)
            return true
        }
        remote.onOutput = { [weak self] data, isReplay in
            guard let self else { return }
            isFeeding = true
            isReplaying = isReplay
            view.feed(byteArray: ArraySlice(data))
            isFeeding = false
            isReplaying = false
            scheduleFindRefresh()
        }
        remote.onReplay = { [weak self] columns, rows, body in
            guard let self else { return body() }
            let terminal = view.getTerminal()
            let saved = (terminal.cols, terminal.rows)
            let resized = columns > 0 && rows > 0 && (columns != saved.0 || rows != saved.1)
            if resized { terminal.resize(cols: columns, rows: rows) }
            body()
            if resized {
                terminal.resize(cols: saved.0, rows: saved.1)
                view.setNeedsDisplay()
            }
        }
        remote.onReset = { [weak self] in
            self?.view.getTerminal().resetToInitialState()
            self?.view.getTerminal().clearScrollback()
        }
    }

    // MARK: Find in Page (`TerminalFindSource`)

    var terminalSelection: String? { view.getSelection().flatMap { $0.isEmpty ? nil : $0 } }

    func selectTerminalMatch(_ pattern: String, options: DocumentSearchOptions, forward: Bool) -> Bool {
        forward ? view.findNext(pattern, options: SearchOptions(options)) : view.findPrevious(pattern, options: SearchOptions(options))
    }

    func terminalMatches(_ pattern: String, options: DocumentSearchOptions, limit: Int) -> (index: Int, total: Int) {
        view.searchMatchSummary(pattern, options: SearchOptions(options), limit: limit)
    }

    func clearTerminalSearch() { view.clearSearch() }
    func invalidateTerminalSearch() { view.invalidateSearchCache() }
    func focusTerminal() { view.focusWithHardwareKeyboard() }

    func send(source: TerminalView, data: ArraySlice<UInt8>) {
        // While output is fed in, this is the emulator answering a query in it. The answer to an
        // old one would arrive as typing, and nobody typed what can't be sent.
        if isFeeding, isReplaying || remote.state != .attached { return }
        if !isFeeding { onUserInput?() }
        remote.send(Data(data))
    }

    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) { remote.resize(columns: newCols, rows: newRows) }

    func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
        guard let url = URL(string: link), let scheme = url.scheme?.lowercased() else { return }
        if scheme == "file" { onOpenPath?(HostPathLink(path: url.path)) }
        guard ["http", "https"].contains(scheme) else { return }
        UIApplication.shared.open(url)
    }

    func clipboardCopy(source: TerminalView, content: Data) {
        // Old output never replaces what's on the clipboard now.
        if !isReplaying, let text = String(data: content, encoding: .utf8) { UIPasteboard.general.string = text }
    }

    /// A program on a host never reads this iPad's clipboard.
    func clipboardRead(source: TerminalView) -> Data? { nil }
    func setTerminalTitle(source: TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func scrolled(source: TerminalView, position: Double) {}
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
}

private extension SwiftTerm.SearchOptions {
    init(_ options: DocumentSearchOptions) {
        self.init(caseSensitive: options.isCaseSensitive, regex: options.isRegex, wholeWord: options.isWholeWord)
    }
}

/// SwiftTerm's view in the system's colors, taking the keyboard when it's shown.
final class IPadTerminalView: TerminalView {
    var onFirstShown: (() -> Void)?
    var contextMenuBuilder: (() -> UIMenu?)?
    var onSelectionChanged: (() -> Void)?
    /// Where the finger or pointer last was, for the menu that opens there.
    private var lastPoint: CGPoint?
    var pathLinkAtLastPoint: HostPathLink? { lastPoint.flatMap { pathLink(at: $0) } }
    private var touchAccessory: UIView?
    private var wantsFocus = false
    private var keyboardObservers: Set<AnyCancellable> = []

    // Keep the iPadOS input assistant / shortcut bar off alongside SwiftTerm's own
    // `autocorrectionType = .no` and `spellCheckingType = .no` when `inputAccessoryView` is nil.
    @objc var inlinePredictionType: UITextInlinePredictionType = .no
    @objc var grammarCheckingType: UITextGrammarCheckingType = .no
    @objc var mathExpressionCompletionType: UITextMathExpressionCompletionType = .no
    @objc var writingToolsBehavior: UIWritingToolsBehavior = .none

    override var inputAssistantItem: UITextInputAssistantItem {
        let item = super.inputAssistantItem
        if !item.leadingBarButtonGroups.isEmpty { item.leadingBarButtonGroups = [] }
        if !item.trailingBarButtonGroups.isEmpty { item.trailingBarButtonGroups = [] }
        return item
    }

    override func selectionChanged(source: Terminal) {
        super.selectionChanged(source: source)
        onSelectionChanged?()
    }

    func pathLink(at point: CGPoint) -> HostPathLink? {
        // `ls --hyperlink` says where its link leads; the text may not.
        if let explicit = explicitLink(at: point) {
            return URL(string: explicit).flatMap { $0.isFileURL ? HostPathLink(path: $0.path) : nil }
        }
        return wrappedLine(at: point).flatMap { HostPathLink.link(atColumn: $0.column, in: $0.text) }
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        if bounds.contains(point) { lastPoint = point }
        return super.hitTest(point, with: event)
    }

    override init(frame: CGRect, font: UIFont?) {
        super.init(frame: frame, font: font)
        touchAccessory = inputAccessoryView
        updateInputAccessory()
        for name in [Notification.Name.GCKeyboardDidConnect, .GCKeyboardDidDisconnect] {
            NotificationCenter.default.publisher(for: name)
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in
                    MainActor.assumeIsolated { self?.updateInputAccessory() }
                }
                .store(in: &keyboardObservers)
        }
        applyAppearance()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: IPadTerminalView, _) in view.applyAppearance() }
        CompactMenuPresenter.install(on: self) { [weak self] in
            self?.contextMenuBuilder?()
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    override func becomeFirstResponder() -> Bool {
        updateInputAccessory()
        return super.becomeFirstResponder()
    }

    /// SwiftTerm's touch key bar is only needed without a hardware keyboard; hiding it while one
    /// is attached keeps the bottom of the screen clear.
    private func updateInputAccessory() {
        let wanted = GCKeyboard.coalesced == nil ? touchAccessory : nil
        guard inputAccessoryView !== wanted else { return }
        if wanted == nil {
            (touchAccessory as? TerminalAccessory)?.controlModifier = false
            inputView = nil
        }
        inputAccessoryView = wanted
        if isFirstResponder { reloadInputViews() }
    }

    /// Takes the keyboard now, or once a pane or popup shows the view.
    func focusWhenShown() {
        wantsFocus = true
        DispatchQueue.main.async { self.takeWantedFocus() }
    }

    private func takeWantedFocus() {
        guard wantsFocus, window != nil, becomeFirstResponder() else { return }
        wantsFocus = false
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if wantsFocus, window != nil { DispatchQueue.main.async { self.takeWantedFocus() } }
    }

    private func applyAppearance() {
        nativeBackgroundColor = UIColor.paneTerminalBackground.resolvedColor(with: traitCollection)
        nativeForegroundColor = UIColor.paneLabel.resolvedColor(with: traitCollection)
        backgroundColor = nativeBackgroundColor
        setNeedsDisplay()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let onFirstShown, window != nil, bounds.width > 0 else { return }
        self.onFirstShown = nil
        DispatchQueue.main.async {
            onFirstShown()
            _ = self.becomeFirstResponder()
        }
    }
}

/// A host terminal in a pane or popup.
struct IPadTerminalPane: View {
    @EnvironmentObject private var model: IPadModel
    @Environment(\.isOccludedByPopup) private var isOccluded
    let entryID: SmartEntry.ID

    var body: some View {
        if let terminal = model.hostTerminal(entryID) {
            let occluded = isOccluded
            VStack(spacing: 0) {
                HostTerminalBar(terminal.remote)
                FindPane(terminal, title: "Find in Terminal") {
                    Host(terminal: terminal) { [weak terminal, weak model, entryID] in
                        guard !occluded, let terminal, let model else { return nil }
                        return Self.makeMenu(for: terminal, model: model, entryID: entryID)
                    }
                    .padding(.leading, 8)
                    .background(Color(uiColor: .paneTerminalBackground))
                }
                .id(ObjectIdentifier(terminal))
            }
        } else if let start = model.terminals.session(entryID)?.starting, let sync = model.hostBranches {
            HostTerminalStartingView(start, sync: sync) {
                Button("Retry") { model.retryStartingTerminal(entryID) }.buttonStyle(.borderedProminent)
            }
        }
    }

    private static func makeMenu(for terminal: IPadTerminal, model: IPadModel, entryID: SmartEntry.ID) -> UIMenu {
        let view = terminal.view
        let remote = terminal.remote
        let record = remote.record
        let remotePath = remote.terminal?.directory ?? record.path
        let canCopy = view.canPerformAction(#selector(UIResponderStandardEditActions.copy(_:)), withSender: nil)
        let canPaste = remote.state == .attached && !remote.isOver && UIPasteboard.general.hasStrings

        let copy = UIAction(title: "Copy", image: UIImage(systemName: "doc.on.doc"),
                            attributes: canCopy ? [] : .disabled) { [weak view] _ in
            view?.copy(nil)
        }
        let paste = UIAction(title: "Paste", image: UIImage(systemName: "doc.on.clipboard"),
                             attributes: canPaste ? [] : .disabled) { [weak view] _ in
            view?.paste(nil)
        }
        let selectAll = UIAction(title: "Select All", image: UIImage(systemName: "selection.pin.in.out")) { [weak view] _ in
            view?.selectAll(nil)
        }

        let clearScreen = UIAction(title: "Clear Screen", image: UIImage(systemName: "clear")) { [weak model] _ in
            model?.clearTerminalScreen(entryID)
        }
        let clearScrollback = UIAction(title: "Clear Scrollback", image: UIImage(systemName: "trash")) { [weak model] _ in
            model?.clearTerminalScrollback(entryID)
        }

        let newTitle = record.branch == nil
            ? "New Terminal Here"
            : "New Terminal on \(record.placeTitle)"
        let newTerminal = UIAction(title: newTitle, image: UIImage(systemName: "terminal")) { [weak model] _ in
            model?.newHostTerminal(like: record, remotePath: remotePath)
        }
        let copyPath = UIAction(title: "Copy Remote Path", image: UIImage(systemName: "doc.on.doc")) { [weak model] _ in
            model?.copyToPasteboard(remotePath)
        }

        let open = view.pathLinkAtLastPoint.map { link in
            UIAction(title: "Open \(link.name)", image: UIImage(systemName: "doc.text")) { [weak terminal] _ in terminal?.onOpenPath?(link) }
        }

        return UIMenu(children: [
            UIMenu(options: .displayInline, children: open.map { [$0] } ?? []),
            UIMenu(options: .displayInline, children: [copy, paste, selectAll]),
            UIMenu(options: .displayInline, children: [clearScreen, clearScrollback]),
            UIMenu(options: .displayInline, children: [newTerminal, copyPath])
        ])
    }

    private struct Host: UIViewRepresentable {
        let terminal: IPadTerminal
        let menuBuilder: () -> UIMenu?

        func makeUIView(context: Context) -> UIView {
            let container = UIView()
            terminal.view.contextMenuBuilder = menuBuilder
            terminal.view.frame = container.bounds
            terminal.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            container.addSubview(terminal.view)
            return container
        }

        func updateUIView(_ container: UIView, context: Context) {
            terminal.view.contextMenuBuilder = menuBuilder
        }
    }
}

enum IPadTerminalAlert: Identifiable {
    case busy(SmartEntry.ID, command: String, host: String)
    case unreachable(SmartEntry.ID, host: String)

    var id: SmartEntry.ID {
        switch self {
        case .busy(let id, _, _), .unreachable(let id, _): id
        }
    }

    var title: String {
        switch self {
        case .busy(_, let command, let host): "End “\(command)” on \(host)?"
        case .unreachable(_, let host): "\(host) can’t be reached to end this shell."
        }
    }

    var message: String {
        switch self {
        case .busy: "Closing this terminal ends the running command. Its files stay on the host."
        case .unreachable:
            "It may still be running there. If you remove it, New Terminal with Options can still find it once the host is back."
        }
    }
}

extension IPadModel {
    private static let hostTerminalsURL = HostTerminalStore.url(in: .applicationSupportDirectory)

    private func updateHostTerminals(_ change: (inout HostTerminalStore, String) -> Void) {
        guard let project = workspace?.id else { return }
        var store = HostTerminalStore.load(from: Self.hostTerminalsURL)
        change(&store, project.value.uuidString)
        do { try store.save(to: Self.hostTerminalsURL) } catch {
            message = "Couldn’t save the terminal list: \(error.localizedDescription)"
        }
    }

    /// Before the project's layout is read, so its panes find them. Each attaches when it's first shown.
    func restoreHostTerminals(_ project: Identity<Workspace>) {
        for record in HostTerminalStore.load(from: Self.hostTerminalsURL).records(for: project.value.uuidString) { terminals.add(host: record) }
    }

    /// The window disconnected. The shells keep running on their hosts.
    func leaveHostTerminals() {
        for terminal in hostTerminals.values { terminal.remote.detach() }
        hostTerminals.removeAll()
        terminals = TerminalSessions()
        terminalHistory = []
    }

    func hostTerminal(_ id: SmartEntry.ID) -> IPadTerminal? {
        if let known = hostTerminals[id] { return known }
        guard let session = terminals.session(id), let record = session.host, let hosts else { return nil }
        return connect(session, to: hosts.terminal(record))
    }

    @discardableResult
    private func connect(_ session: TerminalSession, to remote: RemoteTerminal) -> IPadTerminal {
        let id = session.id
        let terminal = IPadTerminal(remote, title: session.title)
        terminal.view.optionAsMetaKey = settings.bool(for: .terminalOptionAsMeta)
        terminal.onUserInput = { [weak self] in
            guard let self, let pane = self.area.layout.pane(containing: id) else { return }
            self.commitProvisional(pane)
        }
        terminal.onOpenPath = { [weak self, weak remote] link in
            guard let remote else { return }
            self?.openHostPath(link, directory: remote.terminal?.directory ?? remote.record.path, in: remote.record)
        }
        terminal.view.onSelectionChanged = { [weak self] in
            self?.chatSelectionChanged { model in model.entry(id: id).flatMap { model.outputSelectionChatContext($0) } }
        }
        hostTerminals[id] = terminal
        let hostID = remote.record.hostID
        remote.onWorkEnded = { [weak self] in self?.noteHostWorkEnded(on: hostID) }
        remote.onStateChange = { [weak self, weak terminal] in
            // Not within the change itself: it can come from a view being made or closed.
            DispatchQueue.main.async {
                guard let self, let terminal, self.hostTerminals[id] === terminal else { return }
                if case .ended = terminal.remote.state {
                    withAnimation(self.reduceMotion ? nil : Motion.spring) { self.forgetHostTerminal(id) }
                } else {
                    self.terminals.setState(terminal.remote.terminal?.foreground != nil && !terminal.remote.isOver ? .busy : .idle, for: id)
                }
            }
        }
        return terminal
    }

    /// iPadOS suspends the app soon after it leaves the screen, so it lets go of its shells itself.
    func suspendHostTerminals() {
        suspendedTerminals = hostTerminals.filter { $0.value.remote.state != .detached && !$0.value.remote.isOver }.map(\.key)
        for id in suspendedTerminals { hostTerminals[id]?.remote.detach() }
    }

    func resumeHostTerminals() {
        for id in suspendedTerminals { hostTerminals[id]?.remote.attach() }
        suspendedTerminals = []
    }

    // MARK: Opening

    /// `asPopup` is the placement asked for before a host had to be chosen; nil uses the default.
    func showTerminalOptions(asPopup: Bool? = nil) {
        guard let root = workspace?.root, let hosts else { return }
        terminalOptions = TerminalOptionsModel(
            hosts: hosts, hostID: runHost?.id, branch: git?.checkedOutBranch, runsLocally: false,
            shown: Set(terminals.sessions.compactMap { $0.host?.run.id }),
            project: { host in
                #if canImport(PreGit)
                return (try? EmbeddedGitTransfer.repositoryRoot(root)).flatMap { HostProjectIDs.known(for: $0, on: host) }
                #else
                return nil
                #endif
            },
            choose: { [weak self] choice in
                guard let self else { return }
                terminalOptions = nil
                switch choice {
                case .local: break
                case .newOnHost(let host, let branch): newHostTerminal(on: host, branch: branch, asPopup: asPopup)
                case .attach(let record, let connection): openHostTerminal(record, over: connection, asPopup: asPopup)
                }
            })
    }

    /// A shell in the worktree of `branch`, or of the branch checked out here, or directly in `directory`
    /// on `host` without sending anything. Its pane or popup shows right away; the shell takes it over once it runs.
    func newHostTerminal(on host: ExecutionHostProfile, directory: String? = nil, branch: String? = nil,
                         splitting edge: MainAreaLayout.Edge? = nil, asPopup: Bool? = nil,
                         fromSidebar: Bool = false, sourceEntryID: SmartEntry.ID? = nil) {
        guard let root = workspace?.root else { return }
        let before = area
        let session = terminals.add(startingOn: host.id, hostName: host.name, directory: directory, branch: directory == nil ? branch ?? git?.checkedOutBranch : nil, workingDirectory: root)
        if asPopup == true {
            showPopup(session.entry, fromSidebar: fromSidebar, sourceEntryID: sourceEntryID)
        } else if let edge {
            open(session.entry, splitting: edge, fromSidebar: fromSidebar)
        } else if asPopup == false {
            open(session.entry, fromSidebar: fromSidebar, asPopup: false, provisional: false)
        } else {
            openFromView(session.entry, replacingSameKind: true)
        }
        connectStartingTerminal(session.id, undo: (before, area))
    }

    func newHostTerminal(like record: HostTerminalRecord, remotePath: String) {
        guard let host = hosts?.list.hosts.first(where: { $0.id == record.hostID }) else {
            message = "\(record.hostName) is no longer in Settings › Hosts."
            return
        }
        newHostTerminal(on: host, directory: record.branch == nil ? remotePath : nil, branch: record.branch)
    }

    /// The terminal in the focused pane or popup, unless it's only a transcript or couldn't be opened.
    var focusedTerminalID: SmartEntry.ID? {
        area.activeEntry.flatMap { terminals.session($0) }.flatMap { $0.starting?.failure == nil ? $0.id : nil }
    }

    /// Esc goes to the shell, as on the Mac, once there is one.
    var terminalTakesEscape: Bool {
        focusedTerminalID.flatMap { terminals.session($0) }.map { $0.starting == nil } ?? false
    }

    /// From a terminal popup the new shell takes its place, as on the Mac.
    func newTerminal(asPopup: Bool? = nil) {
        guard asPopup == nil, area.popup != nil else { return open(.terminalLauncher, asPopup: asPopup) }
        if let host = runHost { newHostTerminal(on: host) } else { showTerminalOptions() }
    }

    /// ⌘J, as on the Mac: in a terminal, goes back to where it was shown from; otherwise shows
    /// the last-used terminal, or opens one.
    func showTerminal(asPopup: Bool? = nil) {
        if let focused = focusedTerminalID {
            guard let back = showTerminalReturn, back.entry != focused, let entry = entry(id: back.entry) else { return }
            showTerminalReturn = nil
            if area.popups.contains(where: { $0.entry == back.entry }) { openFromView(entry) } else { open(entry) }
            DispatchQueue.main.async {
                if let view = back.responder, view.window != nil { view.becomeFirstResponder() }
            }
            return
        }
        let from = area.activeEntry.map { ($0, cards.window.canvas?.window?.preFirstResponder) }
        // One that couldn't be opened only when there's no other.
        let active = terminals.active, usable = active.filter { $0.starting?.failure == nil }
        if let target = usable.first(where: { $0.id == lastTerminalID }) ?? usable.last ?? active.last {
            if let asPopup { open(target.entry, asPopup: asPopup) } else { openFromView(target.entry, replacingSameKind: true) }
            hostTerminal(target.id)?.view.focusWhenShown()
        } else {
            newTerminal(asPopup: asPopup)
        }
        showTerminalReturn = from
    }

    func clearTerminalScreen(_ id: SmartEntry.ID) {
        guard let terminal = hostTerminal(id) else { return }
        let emulator = terminal.view.getTerminal()
        emulator.clearScrollback()
        if terminal.remote.state == .attached, !terminal.remote.isOver, terminal.remote.terminal?.foreground == nil {
            terminal.remote.send(Data([0x0c]))
        } else {
            terminal.view.feed(text: "\u{1b}[H\u{1b}[2J")
        }
        terminal.view.setNeedsDisplay()
        terminal.refreshFindAfterClear()
    }

    func clearTerminalScrollback(_ id: SmartEntry.ID) {
        guard let terminal = hostTerminal(id) else { return }
        terminal.view.getTerminal().clearScrollback()
        terminal.view.setNeedsDisplay()
        terminal.refreshFindAfterClear()
    }

    /// Retry in a pane whose terminal couldn't be opened.
    func retryStartingTerminal(_ id: SmartEntry.ID) {
        guard terminals.session(id)?.starting?.failure != nil else { return }
        terminals.setFailure(nil, for: id)
        connectStartingTerminal(id)
    }

    /// `undo` is the main area before and after the terminal was shown, to go back to when the
    /// person declines a question.
    func connectStartingTerminal(_ id: SmartEntry.ID, undo: (before: MainAreaState, after: MainAreaState)? = nil) {
        guard let root = workspace?.root, let hosts, let hostBranches, let start = terminals.session(id)?.starting else { return }
        guard let host = hosts.list.hosts.first(where: { $0.id == start.hostID }) else {
            terminals.setFailure("\(start.hostName) is no longer in Settings › Hosts.", for: id)
            return
        }
        Task {
            do {
                let connection: HostConnection
                var ready: HostBranchSync.Ready?
                if start.directory != nil {
                    let workspaceID = HostProjectIDs.known(for: git?.root ?? root, on: host.id) ?? hosts.list.device
                    connection = try await hosts.backend.open(host, workspace: workspaceID) { _ in }
                } else {
                    let prepared = try await hostBranches.prepare(start.branch, on: host, for: .terminal, hostBranchContext(),
                                                                  isWanted: { [weak self] in self?.terminals.session(id) != nil })
                    if git == nil { refreshGit() }
                    connection = prepared.connection
                    ready = prepared
                }
                // The terminal may have closed meanwhile.
                guard terminals.session(id) != nil else { return connection.close() }
                let record: HostTerminalRecord
                do {
                    if let ready {
                        record = try await RemoteTerminal.start(in: ready.worktree, path: ready.path, branch: ready.branch, host: host, over: connection)
                    } else {
                        record = try await RemoteTerminal.start(inDirectory: start.directory ?? "", host: host, over: connection)
                    }
                } catch {
                    connection.close()
                    throw error
                }
                guard let session = terminals.started(id, as: record) else { return await connection.abandon(record.run.id) }
                updateHostTerminals { $0.add(record, for: $1) }
                connect(session, to: hosts.terminal(record, initial: connection)).remote.notice = ready?.notice
                renameInLayout(id, to: session.entry)
            } catch {
                guard terminals.session(id) != nil else { return }
                guard HostBranchSync.isDeclined(error) else { return terminals.setFailure(error.localizedDescription, for: id) }
                let restores = undo.map { area == $0.after } ?? false
                withAnimation(reduceMotion ? nil : Motion.spring) {
                    forgetHostTerminal(id)
                    if restores, let undo { returnToLayout(undo.before) }
                }
            }
        }
    }

    /// Comes back to a shell already running on a host.
    func openHostTerminal(_ record: HostTerminalRecord, over connection: HostConnection, asPopup: Bool? = nil) {
        guard let hosts else { return connection.close() }
        updateHostTerminals { $0.add(record, for: $1) }
        let session = terminals.add(host: record)
        connect(session, to: hosts.terminal(record, initial: connection))
        if asPopup == nil, area.isLaunchingPopup { openFromView(session.entry) }
        else { open(session.entry, asPopup: asPopup) }
    }

    // MARK: Closing

    /// Close on a terminal's row, or on its pane (`closing`). A busy one asks first; one whose host can't be reached stays
    /// until the person removes it.
    func closeHostTerminal(_ id: SmartEntry.ID, confirmed: Bool = false, closing: ClosingPane? = nil) {
        guard let terminal = hostTerminal(id) else { return forgetHostTerminal(id, closing: closing) }
        let host = terminal.remote.record.hostName
        if !confirmed, let command = terminal.remote.terminal?.foreground, !terminal.remote.isOver {
            terminalAlert = .busy(id, command: command, host: host)
            return
        }
        terminal.closing = closing
        Task { [weak self] in
            let result = await terminal.remote.end(confirmed: confirmed)
            if case .ended = result {} else { terminal.closing = nil }
            guard let self, terminals.session(id) != nil else { return }
            switch result {
            case .ended: forgetHostTerminal(id)
            case .busy(let command): terminalAlert = .busy(id, command: command, host: host)
            case .unreachable: terminalAlert = .unreachable(id, host: host)
            }
        }
    }

    func forgetHostTerminal(_ id: SmartEntry.ID, closing: ClosingPane? = nil) {
        var archivedID: SmartEntry.ID?
        if let session = terminals.session(id), let record = session.host,
           settings.int(for: .terminalHistoryLimit) > 0 {
            let terminal = hostTerminals[id]
            let remotePath = terminal?.remote.terminal?.directory ?? record.path
            let exitCode: Int32? = if case .ended(let outcome)? = terminal?.remote.state { outcome.exitCode } else { nil }
            let history = TerminalHistory(
                id: session.historyID,
                title: session.title,
                command: session.command,
                shell: record.hostName,
                directory: URL(filePath: remotePath),
                started: terminal?.started ?? Date(),
                exitCode: exitCode,
                buffer: terminal?.view.getTerminal().getBufferAsData() ?? Data(),
                hostID: record.hostID,
                hostName: record.hostName,
                hostBranch: record.branch
            )
            sidebarActivity.transfer(from: id, to: history.id)
            heldSidebarOrder = heldSidebarOrder?.map { $0 == id ? history.id : $0 }
            updateTerminalHistory(adding: history)
            archivedID = history.id
        }
        if let closing = closing ?? hostTerminals[id]?.closing { closePane(of: closing, reopening: archivedID) }
        hostTerminals.removeValue(forKey: id)?.remote.detach()
        updateHostTerminals { $0.remove(id, for: $1) }
        terminals.remove(id)
        removeFromLayout(id)
    }
}

struct IPadTerminalOptionsSheet: View {
    @ObservedObject var options: TerminalOptionsModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if !options.hosts.isEmpty { TerminalOptionsFields(options) }
                } footer: {
                    TerminalOptionsDetails(options)
                }
                .listRowBackground(PaneColors.cardBackground)
            }
            .scrollContentBackground(.hidden)
            .background(PaneColors.canvasBackground)
            .navigationTitle("New Terminal")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if options.isOpening { ProgressView() } else {
                        Button(title) { options.open() }.disabled(!options.canOpen)
                    }
                }
            }
        }
        .onDisappear { options.close() }
        .accessibilityIdentifier("PreTerminalOptionsSheet")
    }

    private var title: String {
        switch options.folder {
        case .reattach: "Reattach"
        default: "Open"
        }
    }
}
#endif
