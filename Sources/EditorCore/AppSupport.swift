import Foundation

/// Where this copy of Pre keeps machine-wide files (`~/Library/Application Support/<name>`).
/// The folder is named after the running app bundle, so `Pre Dev.app` (built by
/// `scripts/build-app.sh`) never shares settings, skills, tasks or recovered files with the
/// installed `Pre.app`. Outside an app bundle (tests, `swift run`) it is `Pre`.
public enum AppSupport {
    public static let folderName: String = {
        guard Bundle.main.bundlePath.hasSuffix(".app"),
              let name = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String,
              !name.isEmpty else { return "Pre" }
        return name
    }()

    public static func folder(applicationSupport: URL = .applicationSupportDirectory) -> URL {
        applicationSupport.appending(path: folderName, directoryHint: .isDirectory)
    }
}
