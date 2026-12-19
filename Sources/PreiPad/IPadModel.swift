#if os(iOS)
import Foundation
import PreCore
import PreFiles
import SwiftUI

/// A file's text as edited, and the disk version it was read from. Kept while the app runs,
/// so switching files or projects never drops an unsaved edit.
struct Buffer {
    var text: String
    var saved: DiskText
    var canWrite: Bool

    var isEdited: Bool { text != saved.text }
}

enum FileState {
    case none
    case loading
    case open
    /// Not on this device or can't be read. Nothing is written while in this state.
    case unavailable(message: String, canDownload: Bool)
}

@MainActor
final class IPadModel: ObservableObject {
    @Published private(set) var library: ProjectLibrary
    @Published private(set) var selectedProject: Identity<Workspace>?
    @Published private(set) var folder: ProjectFolder?
    @Published private(set) var projectError: ProjectAccessError?
    @Published var folderPath: [URL] = []
    @Published private(set) var selectedFile: URL?
    @Published private(set) var fileState: FileState = .none
    @Published private(set) var buffers: [URL: Buffer] = [:]
    @Published var message: String?
    /// The file whose save found newer contents on disk, waiting for Overwrite or Reload.
    @Published var conflict: URL?

    init(library: ProjectLibrary) {
        self.library = library
        if let place = library.lastOpened, library.project(place.project) != nil {
            select(place.project)
            if let file = place.file, let workspace = folder?.workspace {
                let url = workspace.url(for: file)
                folderPath = Self.folders(from: workspace.root, to: url)
                open(url)
            }
        }
    }

    var workspace: LocalWorkspace? { folder?.workspace }

    // MARK: Projects

    func refreshProjects() {
        library.reconcile()
        if let selectedProject, library.project(selectedProject) == nil { select(nil) }
        persist()
    }

    func select(_ id: Identity<Workspace>?) {
        guard id != selectedProject || folder == nil else { return }
        selectedProject = id
        folder = nil
        projectError = nil
        folderPath = []
        closeFile()
        guard let id else { return }
        do {
            folder = try library.open(id)
        } catch let error as ProjectAccessError {
            projectError = error
        } catch {
            message = error.localizedDescription
        }
        library.lastOpened = OpenedPlace(project: id, file: nil)
        persist()
    }

    func createProject(named name: String) {
        do {
            let project = try library.createProject(named: name)
            persist()
            select(project.id)
        } catch {
            message = error.localizedDescription
        }
    }

    /// A folder chosen in Files: added as a new project, or the one whose access was lost.
    func addFolder(_ url: URL, reconnecting id: Identity<Workspace>?) {
        do {
            if let id {
                try library.reconnect(id, to: url)
                persist()
                selectedProject = nil
                select(id)
            } else {
                let project = try library.addFolder(url)
                persist()
                select(project.id)
            }
        } catch {
            message = error.localizedDescription
        }
    }

    func remove(_ id: Identity<Workspace>) {
        if id == selectedProject { select(nil) }
        library.remove(id)
        persist()
    }

    private func persist() {
        do { try library.save() } catch { message = "Couldn’t save the project list: \(error.localizedDescription)" }
    }

    // MARK: Folders

    func children(of url: URL) async throws -> [(node: FileNode, availability: FileAvailability)] {
        guard let workspace else { return [] }
        return try await Task.detached {
            try CoordinatedFiles.children(of: url, in: workspace).map { ($0, CoordinatedFiles.availability(of: $0.url)) }
        }.value
    }

    private static func folders(from root: URL, to file: URL) -> [URL] {
        var folders: [URL] = []
        var current = FileNode.canonical(file.deletingLastPathComponent())
        while current != root, current.path.hasPrefix(root.path + "/") {
            folders.insert(current, at: 0)
            current = FileNode.canonical(current.deletingLastPathComponent())
        }
        return folders
    }

    // MARK: Files

    func open(_ url: URL) {
        guard let workspace, let id = selectedProject else { return }
        selectedFile = url
        if let relative = try? workspace.relativePath(of: url) {
            library.lastOpened = OpenedPlace(project: id, file: relative)
            persist()
        }
        if buffers[url] != nil {
            fileState = .open
            return
        }
        load(url)
    }

    func retry() {
        if let selectedFile { load(selectedFile) }
    }

    func download() {
        guard let selectedFile else { return }
        do { try CoordinatedFiles.startDownloading(selectedFile) } catch { message = error.localizedDescription }
    }

    private func load(_ url: URL) {
        guard let workspace else { return }
        if CoordinatedFiles.availability(of: url) == .notDownloaded {
            // Reading would wait for a download that can't happen offline.
            fileState = .unavailable(message: "“\(url.lastPathComponent)” isn’t downloaded to this iPad.", canDownload: true)
            return
        }
        fileState = .loading
        Task {
            let result = await Task.detached { () -> Result<(DiskText, Bool), Error> in
                Result {
                    let text = try CoordinatedFiles.read(url)
                    let access = try workspace.access(to: url, in: workspace.id)
                    return (text, access.contains(.write))
                }
            }.value
            guard selectedFile == url else { return }
            switch result {
            case .success(let (text, canWrite)):
                buffers[url] = Buffer(text: text.text, saved: text, canWrite: canWrite)
                fileState = .open
            case .failure(TextFile.ReadError.unsupportedEncoding):
                fileState = .unavailable(message: "“\(url.lastPathComponent)” isn’t a text file Pre can open.", canDownload: false)
            case .failure(let error):
                fileState = .unavailable(message: error.localizedDescription, canDownload: false)
            }
        }
    }

    private func closeFile() {
        selectedFile = nil
        fileState = .none
    }

    func binding(for url: URL) -> Binding<String> {
        Binding(get: { self.buffers[url]?.text ?? "" },
                set: { self.buffers[url]?.text = $0 })
    }

    /// Saves the open file. `force` replaces whatever is on disk (after a conflict).
    func save(force: Bool = false) {
        guard let url = selectedFile, let buffer = buffers[url], buffer.isEdited || force else { return }
        let text = buffer.text
        let format = buffer.saved.format
        let expected = force ? nil : buffer.saved.digest
        Task {
            let result = await Task.detached {
                Result { try CoordinatedFiles.write(text, format: format, to: url, replacing: expected) }
            }.value
            switch result {
            case .success(let digest):
                buffers[url]?.saved = DiskText(text: text, format: format, digest: digest)
            case .failure(CoordinatedFileError.changedOnDisk):
                conflict = url
            case .failure(let error):
                message = "Couldn’t save “\(url.lastPathComponent)”. Your changes are still here. \(error.localizedDescription)"
            }
        }
    }

    /// Drops the draft and reads the file again.
    func reload() {
        guard let url = selectedFile else { return }
        buffers[url] = nil
        load(url)
    }
}
#endif
