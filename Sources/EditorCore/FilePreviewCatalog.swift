import Foundation
import UniformTypeIdentifiers

/// How a file behaves with respect to the editor and preview system.
public enum FilePreviewBehavior: Equatable, Sendable {
    /// Editable text file that also supports a live rendered preview (e.g. Markdown, HTML, SVG, CSV).
    case textWithPreview
    /// Non-text / binary file that opens directly in preview rather than the text editor (e.g. PDF, images, media, external app documents).
    case previewOnly
    /// Ordinary source or plain-text file (opens in the text editor; File Explorer can still preview it).
    case textOnly
}

/// Extensible format descriptor matching file extensions or `UTType` conformance.
/// Future renderer extensions can register new descriptors with higher priority to override built-ins.
public struct FilePreviewDescriptor: Equatable, Sendable, Identifiable {
    public let id: String
    public let displayName: String
    public let extensions: Set<String>
    public let conformingTypes: Set<String>
    public let behavior: FilePreviewBehavior
    public let priority: Int

    public init(
        id: String,
        displayName: String,
        extensions: Set<String> = [],
        conformingTypes: Set<String> = [],
        behavior: FilePreviewBehavior,
        priority: Int = 50
    ) {
        self.id = id
        self.displayName = displayName
        self.extensions = Set(extensions.map { $0.lowercased() })
        self.conformingTypes = conformingTypes
        self.behavior = behavior
        self.priority = priority
    }

    public func matches(url: URL, contentType: UTType? = nil) -> Bool {
        let ext = url.pathExtension.lowercased()
        if !ext.isEmpty, extensions.contains(ext) {
            return true
        }
        guard !conformingTypes.isEmpty else { return false }
        let resolved = contentType ?? (!ext.isEmpty ? UTType(filenameExtension: ext) : nil)
        guard let resolved else { return false }
        return conformingTypes.contains { identifier in
            guard let target = UTType(identifier) else { return false }
            return resolved.conforms(to: target)
        }
    }
}

/// Registry of previewable file formats, ordered by priority so custom/extension descriptors
/// can cleanly override built-in ones without hard-coding switch statements.
public struct FilePreviewCatalog: Sendable {
    public private(set) var descriptors: [FilePreviewDescriptor]

    public init(descriptors: [FilePreviewDescriptor]) {
        self.descriptors = descriptors.sorted { lhs, rhs in
            if lhs.priority != rhs.priority { return lhs.priority > rhs.priority }
            return lhs.id < rhs.id
        }
    }

    public mutating func register(_ descriptor: FilePreviewDescriptor) {
        descriptors.removeAll { $0.id == descriptor.id }
        descriptors.append(descriptor)
        descriptors.sort { lhs, rhs in
            if lhs.priority != rhs.priority { return lhs.priority > rhs.priority }
            return lhs.id < rhs.id
        }
    }

    /// TypeScript files, which the system takes for MPEG transport streams.
    private static let sourceExtensions: Set<String> = ["ts", "mts"]

    /// The highest-priority matching descriptor for `url`, or `nil` for plain text/source files.
    public func descriptor(for url: URL, contentType: UTType? = nil) -> FilePreviewDescriptor? {
        guard !Self.sourceExtensions.contains(url.pathExtension.lowercased()) else { return nil }
        let resolved = contentType ?? Self.contentType(for: url)
        return descriptors.first { $0.matches(url: url, contentType: resolved) }
    }

    public func behavior(for url: URL, contentType: UTType? = nil) -> FilePreviewBehavior {
        descriptor(for: url, contentType: contentType)?.behavior ?? .textOnly
    }

    public func canPreviewTextFile(_ url: URL, contentType: UTType? = nil) -> Bool {
        behavior(for: url, contentType: contentType) == .textWithPreview
    }

    public func isBinaryPreviewFile(_ url: URL, contentType: UTType? = nil) -> Bool {
        behavior(for: url, contentType: contentType) == .previewOnly
    }

    public static func contentType(for url: URL) -> UTType? {
        let ext = url.pathExtension
        if !ext.isEmpty, let byExt = UTType(filenameExtension: ext) {
            return byExt
        }
        return (try? url.resourceValues(forKeys: [.contentTypeKey]))?.contentType
    }

    /// Built-in descriptors for Pre's native renderers and binary Quick Look formats.
    public static let builtIn = FilePreviewCatalog(descriptors: [
        FilePreviewDescriptor(
            id: "markdown",
            displayName: "Markdown",
            extensions: ["md", "markdown", "mdown", "mkd", "mkdn", "mdx"],
            conformingTypes: ["net.daringfireball.markdown"],
            behavior: .textWithPreview,
            priority: 100
        ),
        FilePreviewDescriptor(
            id: "svg",
            displayName: "SVG",
            extensions: ["svg"],
            conformingTypes: [UTType.svg.identifier],
            behavior: .textWithPreview,
            priority: 100
        ),
        FilePreviewDescriptor(
            id: "html",
            displayName: "HTML",
            extensions: ["html", "htm", "xhtml"],
            conformingTypes: [UTType.html.identifier],
            behavior: .textWithPreview,
            priority: 95
        ),
        FilePreviewDescriptor(
            id: "csv",
            displayName: "CSV / TSV",
            extensions: ["csv", "tsv"],
            conformingTypes: [UTType.commaSeparatedText.identifier, UTType.tabSeparatedText.identifier],
            behavior: .textWithPreview,
            priority: 90
        ),
        FilePreviewDescriptor(
            id: "pdf",
            displayName: "PDF",
            extensions: ["pdf"],
            conformingTypes: [UTType.pdf.identifier],
            behavior: .previewOnly,
            priority: 100
        ),
        FilePreviewDescriptor(
            id: "image",
            displayName: "Image",
            extensions: ["png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "tif", "tiff", "bmp", "ico", "icns", "avif"],
            conformingTypes: [UTType.image.identifier],
            behavior: .previewOnly,
            priority: 80
        ),
        FilePreviewDescriptor(
            id: "media",
            displayName: "Audio & Video",
            extensions: ["mp4", "mov", "m4v", "webm", "avi", "mkv", "mp3", "m4a", "wav", "aac", "flac", "ogg", "aiff"],
            conformingTypes: [UTType.audiovisualContent.identifier, UTType.audio.identifier, UTType.movie.identifier],
            behavior: .previewOnly,
            priority: 60
        ),
        FilePreviewDescriptor(
            id: "external-document",
            displayName: "Document",
            extensions: [
                "doc", "docx", "xls", "xlsx", "ppt", "pptx",
                "pages", "numbers", "key", "rtf", "rtfd", "epub",
                "usdz", "usd", "usda", "usdc", "obj", "stl", "dae", "scn",
                "ttf", "otf", "woff", "woff2",
                "sketch", "fig", "afdesign", "afphoto", "afpub", "psd", "ai", "eps", "blend",
                "zip", "dmg"
            ],
            conformingTypes: [
                UTType.rtf.identifier,
                UTType.rtfd.identifier,
                UTType.epub.identifier,
                UTType.usdz.identifier,
                UTType.font.identifier,
                UTType.spreadsheet.identifier,
                UTType.presentation.identifier
            ],
            behavior: .previewOnly,
            priority: 40
        )
    ])
}
