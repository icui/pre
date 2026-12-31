import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Saving pasted images on this device; `Payload` and reading them back live in PreAgents.
public extension ChatImages {
    static let folderName = "images"
    /// Longest edge after downscaling; larger images cost tokens without helping the model.
    static let maxPixelSize = 2000
    /// A PNG larger than this is saved as JPEG instead, so the base64 stays under Claude's 5 MB per image.
    static let maxBytes = 3_500_000

    static func folder(main: URL) -> URL {
        ChatArchive.folder(main: main).appending(path: folderName, directoryHint: .isDirectory)
    }

    /// Saves image data in any format ImageIO reads (PNG, TIFF, JPEG, HEIC…), downscaled to
    /// `maxPixelSize`, and returns its attachment. Nil when the data isn't an image.
    static func save(_ data: Data, title: String, main: URL, keepOutOfGit: Bool = true,
                            fileManager: FileManager = .default) throws -> ChatAttachment? {
        guard let (encoded, type) = encode(data) else { return nil }
        _ = try PreFolder.prepare(main: main, keepOutOfGit: keepOutOfGit, fileManager: fileManager)
        let folder = folder(main: main)
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        let ext = type == .png ? "png" : "jpg"
        let url = folder.appending(path: UUID().uuidString + "." + ext, directoryHint: .notDirectory)
        try encoded.write(to: url, options: .atomic)
        return ChatAttachment(kind: .image, title: title, text: "", path: url.path)
    }

    /// PNG, or JPEG when the PNG would be larger than `maxBytes`.
    static func encode(_ data: Data) -> (Data, UTType)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 0 else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        if let png = write(image, as: .png), png.count <= maxBytes { return (png, .png) }
        return write(image, as: .jpeg, quality: 0.85).map { ($0, .jpeg) }
    }

    private static func write(_ image: CGImage, as type: UTType, quality: Double? = nil) -> Data? {
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, type.identifier as CFString, 1, nil) else { return nil }
        let properties = quality.map { [kCGImageDestinationLossyCompressionQuality: $0] as CFDictionary }
        CGImageDestinationAddImage(destination, image, properties)
        return CGImageDestinationFinalize(destination) ? output as Data : nil
    }

    /// Points a saved chat's images at `main` when the folder they were saved under is gone. iPadOS
    /// moves an app's own folder when the app is updated.
    static func relocate(_ session: inout ChatSession, main: URL, fileManager: FileManager = .default) {
        for index in session.messages.indices {
            session.messages[index].attachments = relocated(session.messages[index].attachments, main: main, fileManager: fileManager)
        }
        for index in session.pinnedContext.indices {
            let pin = session.pinnedContext[index]
            session.pinnedContext[index] = PinnedChatContext(
                attachment: relocated([pin.attachment], main: main, fileManager: fileManager)[0], source: pin.source)
        }
        if let steer = session.pendingSteer {
            session.pendingSteer?.attachments = relocated(steer.attachments, main: main, fileManager: fileManager)
        }
    }

    static func relocated(_ attachments: [ChatAttachment], main: URL, fileManager: FileManager = .default) -> [ChatAttachment] {
        attachments.map { attachment in
            guard attachment.kind == .image, let path = attachment.path, !fileManager.fileExists(atPath: path) else { return attachment }
            let here = folder(main: main).appending(path: (path as NSString).lastPathComponent, directoryHint: .notDirectory).path
            guard fileManager.fileExists(atPath: here) else { return attachment }
            var moved = attachment
            moved.path = here
            return moved
        }
    }

    /// Removes the file of an image taken off a message or unpinned, unless the chat still shows or
    /// sends it: `unsent` is what its message field holds.
    static func deleteIfUnused(_ attachment: ChatAttachment, in session: ChatSession, unsent: [ChatAttachment], main: URL) {
        let used = session.messages.flatMap(\.attachments) + session.pinnedContext.map(\.attachment)
            + session.queue.flatMap(\.attachments) + (session.pendingSteer?.attachments ?? []) + unsent
        guard !used.contains(where: { $0.path == attachment.path }) else { return }
        delete([attachment], main: main)
    }

    /// Removes a chat's image files; only files inside `.pre/chats/images/` are touched.
    static func delete(_ attachments: [ChatAttachment], main: URL, fileManager: FileManager = .default) {
        let folder = folder(main: main).standardizedFileURL.path + "/"
        for attachment in attachments where attachment.kind == .image {
            guard let path = attachment.path, URL(fileURLWithPath: path).standardizedFileURL.path.hasPrefix(folder) else { continue }
            try? fileManager.removeItem(atPath: path)
        }
    }
}
