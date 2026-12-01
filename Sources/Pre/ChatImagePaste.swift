import AppKit
import EditorCore
import UniformTypeIdentifiers

/// Pasting images into a chat composer: screenshots and copied images become image pills
/// saved under `.pre/chats/images/` (`ChatImages`). Text on the pasteboard always wins, so
/// copying from a document that also offers a picture pastes its text as before.
enum ChatImagePaste {
    enum Source {
        case file(URL)
        case data(NSPasteboard.PasteboardType)
    }

    static let dataTypes: [NSPasteboard.PasteboardType] = [
        .png, .tiff, NSPasteboard.PasteboardType(UTType.jpeg.identifier), NSPasteboard.PasteboardType(UTType.heic.identifier),
    ]

    /// The images on the pasteboard, without reading them: image files copied in Finder, or
    /// image data with no text. Empty for anything else.
    static func sources(on pasteboard: NSPasteboard) -> [Source] {
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !urls.isEmpty {
            let images = urls.filter { (try? $0.resourceValues(forKeys: [.contentTypeKey]).contentType)?.conforms(to: .image) == true }
            return images.count == urls.count ? images.map(Source.file) : []
        }
        if pasteboard.availableType(from: [.string]) != nil { return [] }
        return pasteboard.availableType(from: dataTypes).map { [.data($0)] } ?? []
    }
}

extension WorkspaceWindowModel {
    /// Attaches the pasteboard's images to the focused chat composer (⌘V, from `KeybindingDispatch`:
    /// SwiftUI's text field uses a private field editor, so its own Paste can't be extended).
    /// False leaves the paste to the text field.
    func pasteChatImages(_ pasteboard: NSPasteboard) -> Bool {
        guard let id = imagePasteChat, let main = mainFolder, let session = chats.session(id) else { return false }
        let sources = ChatImagePaste.sources(on: pasteboard)
        guard !sources.isEmpty else { return false }
        let composer = chatComposer(for: id)
        var count = (session.pinnedContext.map(\.attachment) + composer.attachments).filter { $0.kind == .image }.count
        for source in sources {
            let loaded: (Data, String?)? = switch source {
            case .file(let url): (try? Data(contentsOf: url)).map { ($0, url.lastPathComponent) }
            case .data(let type): pasteboard.data(forType: type).map { ($0, nil) }
            }
            guard let (data, name) = loaded else { continue }
            count += 1
            if let attachment = try? ChatImages.save(data, title: name ?? "Image \(count)", main: main,
                                                     keepOutOfGit: keepsDotPreOutOfGit) {
                composer.attachments.append(attachment)
            } else {
                NSSound.beep()
            }
        }
        return true
    }
}
