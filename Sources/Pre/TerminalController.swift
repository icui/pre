import AppKit
import EditorCore
import SwiftTerm
import SwiftUI

/// One terminal's SwiftTerm view and PTY. The window model owns it for the session's lifetime,
/// so the view (and its scrollback) survives moving between panes, popups and the sidebar.
@MainActor
final class TerminalController: NSObject, @preconcurrency LocalProcessTerminalViewDelegate {
    let id: SmartEntry.ID
    let view: PreTerminalView
    /// The foreground job started or ended.
    var stateChanged: (TerminalSession.State) -> Void = { _ in }
    /// The shell or command exited on its own (`exit`, ⌃D, the command finished) or was
    /// killed; the exit code as a shell reports it.
    var exited: (Int32) -> Void = { _ in }
    private(set) var state: TerminalSession.State = .idle
    private var poll: Timer?
    private var shellPid: pid_t = 0
    private var isClosing = false

    init(id: SmartEntry.ID, title: String) {
        self.id = id
        view = PreTerminalView(frame: NSRect(x: 0, y: 0, width: 640, height: 400))
        super.init()
        view.processDelegate = self
        view.setAccessibilityLabel("Terminal \(title)")
        view.setAccessibilityRoleDescription("terminal")
    }

    /// `pollsForeground`: interactive shells report busy while a job holds the foreground;
    /// a command terminal is busy until it exits, so it skips the poll.
    func start(_ launch: TerminalLaunch, pollsForeground: Bool = true) {
        view.startProcess(executable: launch.executable, args: launch.arguments,
                          environment: launch.environment, execName: launch.execName,
                          currentDirectory: launch.workingDirectory)
        shellPid = view.process.shellPid
        guard pollsForeground else { return }
        // A PTY has no event for "a job took the foreground"; Terminal polls the same way.
        poll = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshState() }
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

    /// Hangs up the shell and its foreground job, as closing a Terminal window does, then
    /// kills whatever is left and reaps the shell off the main thread.
    func close() {
        guard !isClosing else { return }
        isClosing = true
        poll?.invalidate()
        poll = nil
        let pid = shellPid
        let fd = view.process.childfd
        let foreground = fd >= 0 ? tcgetpgrp(fd) : -1
        if foreground > 0, foreground != pid { kill(-foreground, SIGHUP) }
        if pid > 0 { kill(pid, SIGHUP) }
        view.processDelegate = nil
        if view.process.running { view.process.terminate() }
        // Already reaped by SwiftTerm when the process exited on its own.
        guard pid > 0, kill(pid, 0) == 0 else { return }
        DispatchQueue.global(qos: .utility).async {
            var status: Int32 = 0
            for _ in 0..<20 {
                if waitpid(pid, &status, WNOHANG) != 0 { return }
                usleep(100_000)
            }
            kill(-pid, SIGKILL)
            kill(pid, SIGKILL)
            waitpid(pid, &status, 0)
        }
    }

    // MARK: LocalProcessTerminalViewDelegate

    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}
    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

    func processTerminated(source: TerminalView, exitCode: Int32?) {
        poll?.invalidate()
        poll = nil
        guard !isClosing else { return }
        exited(TerminalExit.code(waitStatus: exitCode ?? 0))
    }
}

/// SwiftTerm's view with Pre's appearance: the system text colors and monospaced font,
/// following light and dark mode.
final class PreTerminalView: LocalProcessTerminalView {
    override init(frame: CGRect) {
        super.init(frame: frame)
        font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        optionAsMetaKey = false
        applyAppearance()
    }

    required init?(coder: NSCoder) { fatalError() }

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
}

/// Hosts a terminal's view inside a pane or popup card without recreating it.
struct TerminalHostView: NSViewRepresentable {
    let controller: TerminalController
    @Environment(\.isOccludedByPopup) private var isOccluded

    func makeNSView(context: Context) -> NSView {
        let view = FillView(content: controller.view)
        view.isOccluded = isOccluded
        return view
    }

    func updateNSView(_ container: NSView, context: Context) {
        (container as? FillView)?.isOccluded = isOccluded
    }
}
