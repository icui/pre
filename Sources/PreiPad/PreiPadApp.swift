#if os(iOS)
import PreCore
import PreFiles
import PreHostClient
import PreHostUI
import SwiftUI

@main
struct PreiPadApp: App {
    @StateObject private var model: IPadModel
    @StateObject private var hosts: HostsModel

    init() {
        SampleFixture.installIfRequested()
        #if canImport(PreGit)
        GitProbe.runIfRequested()
        #endif
        HostProbe.runIfRequested()
        let library = ProjectLibrary(documents: .documentsDirectory,
                                     listURL: .applicationSupportDirectory.appending(path: "Projects.json"))
        _model = StateObject(wrappedValue: IPadModel(library: library))
        let hosts = HostsModel(listURL: ExecutionHostList.url(in: .applicationSupportDirectory), backend: IPadHostBackend(), localTarget: nil)
        hosts.connectSelected()
        _hosts = StateObject(wrappedValue: hosts)
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .environmentObject(hosts)
        }
    }
}

/// `-PreiPadFixture sample` (simulator checks only, see docs/TEMPORARY.md): writes a small
/// app-managed project and reopens its README, so a launch shows browsing and editing at once.
enum SampleFixture {
    static func installIfRequested() {
        guard UserDefaults.standard.string(forKey: "PreiPadFixture") == "sample" else { return }
        let root = URL.documentsDirectory.appending(path: "Sample", directoryHint: .isDirectory)
        let files = [
            "README.md": "# Sample\n\nAn app-managed project in On My iPad › Pre.\n",
            "Sources/App.swift": "import SwiftUI\n\n@main\nstruct App {}\n",
            "Notes/todo.txt": "Edit me, then press ⌘S.\n"
        ]
        for (path, text) in files {
            let url = root.appending(path: path)
            guard !FileManager.default.fileExists(atPath: url.path) else { continue }
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? text.write(to: url, atomically: true, encoding: .utf8)
        }
        var library = ProjectLibrary(documents: .documentsDirectory,
                                     listURL: .applicationSupportDirectory.appending(path: "Projects.json"))
        if let sample = library.projects.first(where: { $0.location == .appManaged(name: "Sample") }) {
            library.lastOpened = OpenedPlace(project: sample.id, file: try? RelativePath("README.md"))
            try? library.save()
        }
    }
}
#else
@main
enum PreiPadUnsupportedHost {
    static func main() {
        fatalError("PreiPad is an iPadOS target; build it with scripts/build-ipad-sim.sh.")
    }
}
#endif
