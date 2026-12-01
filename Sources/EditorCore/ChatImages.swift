import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Images pasted into a chat, saved under `.pre/chats/images/` so the attachment keeps only a
/// path: the chat file stays small and the transcript can still show the image after a relaunch.
/// Each provider gets the image natively (Claude: base64 `image` block, Codex: `localImage`,
/// Antigravity: ACP `image` block), read from that file when the turn starts.
public enum ChatImages {
    public static let folderName = "images"
    /// Longest edge after downscaling; larger images cost tokens without helping the model.
    public static let maxPixelSize = 2000
    /// A PNG larger than this is saved as JPEG instead, so the base64 stays under Claude's 5 MB per image.
    public static let maxBytes = 3_500_000

    public static func folder(main: URL) -> URL {
        ChatArchive.folder(main: main).appending(path: folderName, directoryHint: .isDirectory)
    }

    /// One image as a provider receives it.
    public struct Payload: Equatable, Sendable {
        public let path: String
        public let mediaType: String
        public let data: Data

        public var base64: String { data.base64EncodedString() }
    }

    /// Saves image data in any format ImageIO reads (PNG, TIFF, JPEG, HEIC…), downscaled to
    /// `maxPixelSize`, and returns its attachment. Nil when the data isn't an image.
    public static func save(_ data: Data, title: String, main: URL, keepOutOfGit: Bool = true,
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

    /// The image attachments' files, in order. A file that's gone is left out.
    public static func payloads(in attachments: [ChatAttachment]) -> [Payload] {
        attachments.compactMap { attachment in
            guard attachment.kind == .image, let path = attachment.path,
                  let data = FileManager.default.contents(atPath: path) else { return nil }
            return Payload(path: path, mediaType: mediaType(forPath: path), data: data)
        }
    }

    static func mediaType(forPath path: String) -> String {
        switch (path as NSString).pathExtension.lowercased() {
        case "jpg", "jpeg": "image/jpeg"
        case "gif": "image/gif"
        case "webp": "image/webp"
        default: "image/png"
        }
    }

    /// Removes a chat's image files; only files inside `.pre/chats/images/` are touched.
    public static func delete(_ attachments: [ChatAttachment], main: URL, fileManager: FileManager = .default) {
        let folder = folder(main: main).standardizedFileURL.path + "/"
        for attachment in attachments where attachment.kind == .image {
            guard let path = attachment.path, URL(fileURLWithPath: path).standardizedFileURL.path.hasPrefix(folder) else { continue }
            try? fileManager.removeItem(atPath: path)
        }
    }
}
