import Foundation
import Testing
@testable import EditorCore

@Suite struct DiskSyncTests {
    private func disk(_ text: String) throws -> DiskText { try TextFile.decode(Data(text.utf8)) }

    @Test func ownSaveIsUnchanged() throws {
        let saved = try disk("a\n")
        let outcome = DiskSync.reconcile(known: saved.digest, text: "a\n", hasUnsavedEdits: false, disk: .text(saved))
        #expect(outcome == .unchanged)
    }

    @Test func cleanBufferReloads() throws {
        let old = try disk("a\n"), new = try disk("b\n")
        #expect(DiskSync.reconcile(known: old.digest, text: "a\n", hasUnsavedEdits: false, disk: .text(new)) == .reload(new))
    }

    @Test func dirtyBufferConflictsUnlessTheDiskMatchesIt() throws {
        let old = try disk("a\n"), new = try disk("b\n")
        #expect(DiskSync.reconcile(known: old.digest, text: "mine\n", hasUnsavedEdits: true, disk: .text(new)) == .conflict(new))
        // An agent wrote exactly what the buffer holds: nothing to choose.
        #expect(DiskSync.reconcile(known: old.digest, text: "b\n", hasUnsavedEdits: true, disk: .text(new)) == .adopt(new))
    }

    @Test func deletedAndUnreadable() throws {
        let old = try disk("a\n")
        #expect(DiskSync.reconcile(known: old.digest, text: "a\n", hasUnsavedEdits: false, disk: .missing) == .deleted)
        let binary = DiskDigest(Data([0xFF, 0x00, 0xFE]))
        #expect(DiskSync.reconcile(known: old.digest, text: "a\n", hasUnsavedEdits: false, disk: .unreadable(binary)) == .unreadable)
        #expect(DiskSync.reconcile(known: binary, text: "a\n", hasUnsavedEdits: false, disk: .unreadable(binary)) == .unchanged)
    }

    @Test func changeKeepsCommonPrefixAndSuffix() {
        let change = DiskSync.change(from: "one\ntwo\nthree\n", to: "one\nTWO!\nthree\n")
        #expect(change?.range == NSRange(location: 4, length: 3))
        #expect(change?.replacement == "TWO!")
        #expect(DiskSync.change(from: "same", to: "same") == nil)
        let append = DiskSync.change(from: "a\n", to: "a\nb\n")
        #expect(append?.range == NSRange(location: 2, length: 0))
        #expect(append?.replacement == "b\n")
        let clear = DiskSync.change(from: "abc", to: "")
        #expect(clear?.range == NSRange(location: 0, length: 3))
    }

    @Test func changeNeverSplitsASurrogatePair() {
        // 😀 and 😁 share their high surrogate; the change must take the whole pair.
        let change = DiskSync.change(from: "x😀y", to: "x😁y")
        #expect(change?.range == NSRange(location: 1, length: 2))
        #expect(change?.replacement == "😁")
    }

    @Test func applyingTheChangeGivesTheNewText() {
        let pairs = [("", "abc"), ("abc", ""), ("hello world", "hello there world"), ("aaaa", "aa"), ("é🙂\n", "é🙃\n")]
        for (old, new) in pairs {
            guard let change = DiskSync.change(from: old, to: new) else { Issue.record("no change"); continue }
            let result = (old as NSString).replacingCharacters(in: change.range, with: change.replacement)
            #expect(result == new)
        }
    }

    @Test func recoveryNamesNeverCollide() {
        let folder = URL(filePath: "/r")
        let date = Date(timeIntervalSince1970: 0)
        var taken: Set<String> = []
        let first = DiskSync.recoveryURL(for: URL(filePath: "/w/Lexer.swift"), in: folder, date: date) { taken.contains($0.path) }
        #expect(first.lastPathComponent.hasPrefix("Lexer (disk version "))
        #expect(first.pathExtension == "swift")
        taken.insert(first.path)
        let second = DiskSync.recoveryURL(for: URL(filePath: "/w/Lexer.swift"), in: folder, date: date) { taken.contains($0.path) }
        #expect(second != first)
        #expect(second.lastPathComponent.contains(" 2)"))
        let noExt = DiskSync.recoveryURL(for: URL(filePath: "/w/Makefile"), in: folder, date: date) { _ in false }
        #expect(noExt.pathExtension == "")
    }
}
