import Foundation
import Testing
@testable import EditorCore

@Suite struct TextFileTests {
    private func temporaryFile(_ name: String = "file.txt") throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appending(path: "pre text \(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appending(path: name)
    }

    /// Reads `bytes` from disk, writes the text back and expects the identical bytes.
    private func roundTrip(_ bytes: [UInt8]) throws -> DiskText {
        let url = try temporaryFile()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        try Data(bytes).write(to: url)
        let read = try TextFile.read(url)
        let digest = try TextFile.write(read.text, format: read.format, to: url)
        #expect(try Data(contentsOf: url) == Data(bytes))
        #expect(digest == read.digest)
        return read
    }

    private func utf16(_ text: String, bigEndian: Bool, bom: Bool) -> [UInt8] {
        var bytes: [UInt8] = bom ? (bigEndian ? [0xFE, 0xFF] : [0xFF, 0xFE]) : []
        for unit in text.utf16 {
            let pair = [UInt8(unit & 0xFF), UInt8(unit >> 8)]
            bytes += bigEndian ? pair.reversed() : pair
        }
        return bytes
    }

    @Test func utf8RoundTrips() throws {
        let read = try roundTrip(Array("é → ✓\n".utf8))
        #expect(read.text == "é → ✓\n")
        #expect(read.format == .standard)
    }

    @Test func utf8ByteOrderMarkIsKept() throws {
        let read = try roundTrip([0xEF, 0xBB, 0xBF] + Array("a\n".utf8))
        #expect(read.text == "a\n")
        #expect(read.format.hasByteOrderMark)
    }

    @Test func crlfIsEditedAsLineFeedsAndSavedAsCRLF() throws {
        let read = try roundTrip(Array("one\r\ntwo\r\n".utf8))
        #expect(read.text == "one\ntwo\n")
        #expect(read.format.lineEnding == .crlf)
        // A line typed (\n) or pasted from elsewhere (\r\n) is saved with the file's ending.
        let saved = try TextFile.encode("one\ntwo\nthree\r\nfour", format: read.format)
        #expect(saved == Data("one\r\ntwo\r\nthree\r\nfour".utf8))
    }

    @Test func classicMacLineEndingsRoundTrip() throws {
        let read = try roundTrip(Array("a\rb\r".utf8))
        #expect(read.text == "a\nb\n")
        #expect(read.format.lineEnding == .cr)
    }

    @Test func mixedLineEndingsAreKeptVerbatim() throws {
        let read = try roundTrip(Array("a\r\nb\nc\rd".utf8))
        #expect(read.text == "a\r\nb\nc\rd")
        #expect(read.format.lineEnding == .mixed)
    }

    @Test func utf16WithByteOrderMarkRoundTrips() throws {
        let little = try roundTrip(utf16("héllo\r\nwörld 🙂\r\n", bigEndian: false, bom: true))
        #expect(little.text == "héllo\nwörld 🙂\n")
        #expect(little.format == TextFormat(encoding: .utf16LittleEndian, hasByteOrderMark: true, lineEnding: .crlf))
        let big = try roundTrip(utf16("héllo\n", bigEndian: true, bom: true))
        #expect(big.text == "héllo\n")
        #expect(big.format.encoding == .utf16BigEndian)
    }

    @Test func utf16WithoutByteOrderMarkIsDetected() throws {
        let little = try roundTrip(utf16("let x = 1\n", bigEndian: false, bom: false))
        #expect(little.text == "let x = 1\n")
        #expect(little.format == TextFormat(encoding: .utf16LittleEndian, hasByteOrderMark: false, lineEnding: .lf))
        let big = try roundTrip(utf16("let x = 1\n", bigEndian: true, bom: false))
        #expect(big.format.encoding == .utf16BigEndian)
    }

    @Test func utf32WithByteOrderMarkRoundTrips() throws {
        var bytes: [UInt8] = [0xFF, 0xFE, 0x00, 0x00]
        for scalar in "a🙂\n".unicodeScalars {
            let v = scalar.value
            bytes += [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8(v >> 24)]
        }
        let read = try roundTrip(bytes)
        #expect(read.text == "a🙂\n")
        #expect(read.format.encoding == .utf32LittleEndian)
    }

    @Test func savingThroughASymbolicLinkKeepsTheLinkAndPermissions() throws {
        let target = try temporaryFile("target.sh")
        defer { try? FileManager.default.removeItem(at: target.deletingLastPathComponent()) }
        let link = target.deletingLastPathComponent().appending(path: "link.sh")
        try Data("old\n".utf8).write(to: target)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: target.path)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        try TextFile.write("new\n", format: .standard, to: link)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == target.path)
        #expect(try String(contentsOf: target, encoding: .utf8) == "new\n")
        let permissions = try FileManager.default.attributesOfItem(atPath: target.path)[.posixPermissions] as? Int
        #expect(permissions == 0o755)
    }

    @Test func emptyFileIsUTF8() throws {
        let read = try roundTrip([])
        #expect(read.text == "")
        #expect(read.format == .standard)
    }

    @Test func latin1AndBinaryAreRefused() throws {
        #expect(throws: TextFile.ReadError.unsupportedEncoding) { try TextFile.decode(Data([0x63, 0x61, 0x66, 0xE9])) }
        #expect(throws: TextFile.ReadError.unsupportedEncoding) { try TextFile.decode(Data([0x89, 0x50, 0x4E, 0x47, 0x00, 0x0D, 0x0A, 0x1A, 0x7F])) }
    }

    @Test func digestChangesWithTheBytes() throws {
        let url = try temporaryFile()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let first = try TextFile.write("a\n", format: .standard, to: url)
        #expect(TextFile.digest(of: url) == first)
        try Data("b\n".utf8).write(to: url)
        #expect(TextFile.digest(of: url) != first)
        try FileManager.default.removeItem(at: url)
        #expect(TextFile.digest(of: url) == nil)
    }
}
