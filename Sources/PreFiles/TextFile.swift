import CryptoKit
import Darwin
import Foundation

/// How a text file is stored on disk, so saving writes it back the way it was read.
public struct TextFormat: Hashable, Sendable {
    public enum Encoding: String, Hashable, Sendable, CaseIterable {
        case utf8, utf16LittleEndian, utf16BigEndian, utf32LittleEndian, utf32BigEndian

        var foundation: String.Encoding {
            switch self {
            case .utf8: .utf8
            case .utf16LittleEndian: .utf16LittleEndian
            case .utf16BigEndian: .utf16BigEndian
            case .utf32LittleEndian: .utf32LittleEndian
            case .utf32BigEndian: .utf32BigEndian
            }
        }

        var byteOrderMark: [UInt8] {
            switch self {
            case .utf8: [0xEF, 0xBB, 0xBF]
            case .utf16LittleEndian: [0xFF, 0xFE]
            case .utf16BigEndian: [0xFE, 0xFF]
            case .utf32LittleEndian: [0xFF, 0xFE, 0x00, 0x00]
            case .utf32BigEndian: [0x00, 0x00, 0xFE, 0xFF]
            }
        }

        public var displayName: String {
            switch self {
            case .utf8: "UTF-8"
            case .utf16LittleEndian: "UTF-16 LE"
            case .utf16BigEndian: "UTF-16 BE"
            case .utf32LittleEndian: "UTF-32 LE"
            case .utf32BigEndian: "UTF-32 BE"
            }
        }
    }

    /// A file with one kind of line ending is edited with `\n` and converted back on save.
    /// A file that mixes them is edited and saved verbatim, so it never changes unasked.
    public enum LineEnding: String, Hashable, Sendable {
        case lf, crlf, cr, mixed

        var separator: String? {
            switch self {
            case .lf: "\n"
            case .crlf: "\r\n"
            case .cr: "\r"
            case .mixed: nil
            }
        }
    }

    public var encoding: Encoding
    public var hasByteOrderMark: Bool
    public var lineEnding: LineEnding

    public init(encoding: Encoding = .utf8, hasByteOrderMark: Bool = false, lineEnding: LineEnding = .lf) {
        self.encoding = encoding
        self.hasByteOrderMark = hasByteOrderMark
        self.lineEnding = lineEnding
    }

    /// New files: UTF-8 without a byte order mark, `\n` line endings.
    public static let standard = TextFormat()
}

/// What a buffer knows about its file's contents on disk: the text as edited (line endings
/// normalized), how to write it back, and a digest of the exact bytes.
public struct DiskText: Equatable, Sendable {
    public var text: String
    public var format: TextFormat
    public var digest: DiskDigest

    public init(text: String, format: TextFormat, digest: DiskDigest) {
        self.text = text
        self.format = format
        self.digest = digest
    }
}

/// A digest of a file's exact bytes, to tell whether it changed since the buffer last saw it.
public struct DiskDigest: Hashable, Sendable {
    let value: Data

    public init(_ data: Data) { value = Data(SHA256.hash(data: data)) }
}

extension DiskDigest: Codable {
    public init(from decoder: Decoder) throws { value = try decoder.singleValueContainer().decode(Data.self) }
    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(value)
    }
}

/// Reading and writing a buffer's file, preserving its encoding and line endings byte for byte.
public enum TextFile {
    public enum ReadError: Error, Equatable {
        /// Not UTF-8, UTF-16 or UTF-32 (or binary).
        case unsupportedEncoding
    }

    public static func read(_ url: URL) throws -> DiskText {
        try decode(Data(contentsOf: url))
    }

    /// Detects the encoding (a byte order mark, else UTF-8, else BOM-less UTF-16 by its zero
    /// bytes) and the line endings. Throws unless writing the result back gives the same bytes.
    public static func decode(_ data: Data) throws -> DiskText {
        let bytes = [UInt8](data)
        let (encoding, hasBOM) = detectEncoding(bytes)
        let body = Data(bytes.dropFirst(hasBOM ? encoding.byteOrderMark.count : 0))
        guard let raw = String(data: body, encoding: encoding.foundation) else { throw ReadError.unsupportedEncoding }
        let lineEnding = detectLineEnding(raw)
        let text = lineEnding == .mixed || lineEnding == .lf ? raw : normalize(raw)
        let format = TextFormat(encoding: encoding, hasByteOrderMark: hasBOM, lineEnding: lineEnding)
        // Anything that wouldn't round-trip (an unpaired surrogate, a BOM inside the text that
        // the decoder dropped) is refused rather than silently rewritten on the next save.
        guard (try? encode(text, format: format)) == data else { throw ReadError.unsupportedEncoding }
        return DiskText(text: text, format: format, digest: DiskDigest(data))
    }

    /// Fast read-only text decoding for workspace search: reuses the exact same encoding
    /// detection rules as `decode(_:)` (BOM for UTF-32/UTF-16/UTF-8, strict UTF-8 without NUL
    /// bytes, and BOM-less UTF-16 LE/BE detection), skipping SHA-256 hashing and round-trip
    /// re-encoding. Returns `nil` for binary or unsupported files.
    public static func decodeForSearch(_ data: Data) -> String? {
        if data.isEmpty { return "" }
        let prefixCount = min(4, data.count)
        var head = [UInt8](repeating: 0, count: prefixCount)
        data.copyBytes(to: &head, count: prefixCount)
        for encoding in [TextFormat.Encoding.utf32LittleEndian, .utf32BigEndian, .utf8, .utf16LittleEndian, .utf16BigEndian] {
            let bom = encoding.byteOrderMark
            if head.starts(with: bom) {
                let body = data.dropFirst(bom.count)
                guard let decoded = String(data: body, encoding: encoding.foundation),
                      !decoded.unicodeScalars.contains("\0") else { return nil }
                return decoded
            }
        }
        let hasNullByte = data.withUnsafeBytes { raw -> Bool in
            guard let base = raw.baseAddress, raw.count > 0 else { return false }
            return memchr(base, 0, raw.count) != nil
        }
        if !hasNullByte {
            return String(validating: data, as: UTF8.self)
        }
        // BOM-less UTF-16 heuristic (matching `detectEncoding`), checking up to the first 8 KiB.
        guard data.count >= 2, data.count.isMultiple(of: 2) else { return nil }
        let sampleCount = min(data.count, 8192) & ~1
        let (evenZeros, oddZeros) = data.withUnsafeBytes { raw -> (Int, Int) in
            let bytes = raw.bindMemory(to: UInt8.self)
            var even = 0, odd = 0
            for index in 0..<sampleCount where bytes[index] == 0 {
                if index.isMultiple(of: 2) { even += 1 } else { odd += 1 }
            }
            return (even, odd)
        }
        let half = sampleCount / 2
        let encoding: TextFormat.Encoding?
        if oddZeros * 2 >= half, evenZeros * 10 < half {
            encoding = .utf16LittleEndian
        } else if evenZeros * 2 >= half, oddZeros * 10 < half {
            encoding = .utf16BigEndian
        } else {
            encoding = nil
        }
        guard let encoding,
              let decoded = String(data: data, encoding: encoding.foundation),
              !decoded.unicodeScalars.contains("\0") else { return nil }
        return decoded
    }

    /// The bytes for `text` in `format`. Line endings typed or pasted into a normalized buffer
    /// are converted to the file's own; a mixed file is written verbatim.
    public static func encode(_ text: String, format: TextFormat) throws -> Data {
        var text = text
        if let separator = format.lineEnding.separator {
            text = normalize(text)
            if separator != "\n" { text = text.replacingOccurrences(of: "\n", with: separator) }
        }
        guard let body = text.data(using: format.encoding.foundation, allowLossyConversion: false) else {
            throw ReadError.unsupportedEncoding
        }
        return format.hasByteOrderMark ? Data(format.encoding.byteOrderMark) + body : body
    }

    /// Atomic, so a failed write leaves the old file in place. Returns the digest of what was
    /// written, which becomes the buffer's known disk revision. A symbolic link stays a link:
    /// the file it points to is replaced (an atomic write to the link would replace the link).
    @discardableResult
    public static func write(_ text: String, format: TextFormat, to url: URL) throws -> DiskDigest {
        // Saves stay on this device; a host or network location never becomes a save target.
        guard url.isFileURL else { throw LocalWorkspaceError.notLocal(url.absoluteString) }
        let data = try encode(text, format: format)
        try data.write(to: url.resolvingSymlinksInPath(), options: .atomic)
        return DiskDigest(data)
    }

    /// The digest of the file's current bytes, nil when it can't be read (deleted, say).
    public static func digest(of url: URL) -> DiskDigest? {
        (try? Data(contentsOf: url)).map(DiskDigest.init)
    }

    static func detectEncoding(_ bytes: [UInt8]) -> (TextFormat.Encoding, hasBOM: Bool) {
        // UTF-32 LE's mark starts with UTF-16 LE's, so check the longer marks first.
        for encoding in [TextFormat.Encoding.utf32LittleEndian, .utf32BigEndian, .utf8, .utf16LittleEndian, .utf16BigEndian]
        where bytes.starts(with: encoding.byteOrderMark) {
            return (encoding, true)
        }
        if !bytes.contains(0), String(validating: bytes, as: UTF8.self) != nil { return (.utf8, false) }
        // BOM-less UTF-16: mostly-ASCII text has a zero in every other byte.
        if bytes.count >= 2, bytes.count.isMultiple(of: 2) {
            var evenZeros = 0, oddZeros = 0
            for (index, byte) in bytes.enumerated() where byte == 0 {
                if index.isMultiple(of: 2) { evenZeros += 1 } else { oddZeros += 1 }
            }
            let half = bytes.count / 2
            if oddZeros * 2 >= half, evenZeros * 10 < half { return (.utf16LittleEndian, false) }
            if evenZeros * 2 >= half, oddZeros * 10 < half { return (.utf16BigEndian, false) }
        }
        return (.utf8, false) // Fails to decode, reported as unsupported.
    }

    static func detectLineEnding(_ text: String) -> TextFormat.LineEnding {
        var lf = false, crlf = false, cr = false
        let units = Array(text.utf16)
        var index = 0
        while index < units.count {
            switch units[index] {
            case 0x0D:
                if index + 1 < units.count, units[index + 1] == 0x0A { crlf = true; index += 1 } else { cr = true }
            case 0x0A:
                lf = true
            default:
                break
            }
            index += 1
        }
        switch (lf, crlf, cr) {
        case (_, false, false): return .lf
        case (false, true, false): return .crlf
        case (false, false, true): return .cr
        default: return .mixed
        }
    }

    /// Every line ending as `\n`.
    static func normalize(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    }
}
