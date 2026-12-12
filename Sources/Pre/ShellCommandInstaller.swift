import AppKit
import EditorCore
import Foundation

/// Settings › Environment › Shell Command: links `Contents/Resources/pre` into `/usr/local/bin`
/// so a terminal can open files and folders in Pre. Pre Dev installs `pre-dev` so it never
/// replaces the installed app's command.
@MainActor
final class ShellCommandInstaller: ObservableObject {
    static let shared = ShellCommandInstaller()

    enum Status: Equatable {
        case notInstalled
        case installed
        /// The link points at another copy of Pre, such as one moved or deleted since.
        case otherPre(String)
        /// Something that isn't Pre's link already has the name.
        case taken
    }

    let commandName = AppSupport.folderName == "Pre" ? "pre" : "pre-dev"
    let directory = "/usr/local/bin"
    var linkPath: String { directory + "/" + commandName }
    let scriptPath = Bundle.main.bundleURL.appending(path: "Contents/Resources/pre").path

    @Published private(set) var status: Status = .notInstalled
    @Published private(set) var errorMessage: String?

    private init() { refresh() }

    func refresh() {
        let manager = FileManager.default
        guard let target = try? manager.destinationOfSymbolicLink(atPath: linkPath) else {
            status = (try? manager.attributesOfItem(atPath: linkPath)) == nil ? .notInstalled : .taken
            return
        }
        if target == scriptPath {
            status = .installed
        } else if target.hasSuffix(".app/Contents/Resources/pre") {
            status = .otherPre(target)
        } else {
            status = .taken
        }
    }

    /// Re-checks first, so a command installed since the row appeared is never replaced.
    func install() {
        refresh()
        switch status {
        case .notInstalled, .otherPre: break
        case .installed, .taken: return
        }
        run(["/bin/mkdir", "-p", directory], ["/bin/ln", "-sfn", scriptPath, linkPath])
    }

    /// Re-checks first, so only Pre's own link is ever deleted.
    func remove() {
        refresh()
        guard status == .installed else { return }
        run(["/bin/rm", "-f", linkPath])
    }

    /// Tries directly, then asks macOS for an administrator password (the usual case, since
    /// `/usr/local/bin` belongs to root).
    private func run(_ commands: [String]...) {
        errorMessage = nil
        if !commands.allSatisfy(Self.runDirectly) {
            let shell = commands.map { $0.map(Self.shellQuoted).joined(separator: " ") }.joined(separator: " && ")
            let source = "do shell script \"\(Self.appleScriptEscaped(shell))\" with administrator privileges"
            var error: NSDictionary?
            NSAppleScript(source: source)?.executeAndReturnError(&error)
            // -128: the person cancelled the password prompt.
            if let error, error[NSAppleScript.errorNumber] as? Int != -128 {
                errorMessage = error[NSAppleScript.errorMessage] as? String ?? "The command couldn’t be changed."
            }
        }
        refresh()
    }

    private static func runDirectly(_ command: [String]) -> Bool {
        let process = Process()
        process.executableURL = URL(filePath: command[0])
        process.arguments = Array(command.dropFirst())
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return false }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }

    private static func shellQuoted(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private static func appleScriptEscaped(_ value: String) -> String {
        value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    }
}
