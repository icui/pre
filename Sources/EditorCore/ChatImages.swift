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

    /// Removes a chat's image files; only files inside `.pre/chats/images/` are touched.
    static func delete(_ attachments: [ChatAttachment], main: URL, fileManager: FileManager = .default) {
        let folder = folder(main: main).standardizedFileURL.path + "/"
        for attachment in attachments where attachment.kind == .image {
            guard let path = attachment.path, URL(fileURLWithPath: path).standardizedFileURL.path.hasPrefix(folder) else { continue }
            try? fileManager.removeItem(atPath: path)
        }
    }
}
