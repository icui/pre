import Foundation
import Testing
@testable import EditorCore

@Suite struct UnsavedChangesTests {
    @Test func editingAndUndoingBackClearsDirty() {
        var state = SavedState(savedText: "let a = 1\n")
        #expect(!state.isDirty("let a = 1\n"))
        #expect(state.isDirty("let a = 12\n"))
        // Undoing back to the saved text is clean again.
        #expect(!state.isDirty("let a = 1\n"))
        state.markSaved("let a = 12\n")
        #expect(!state.isDirty("let a = 12\n"))
        #expect(state.isDirty("let a = 1\n"))
    }

    @Test func closingTheLastViewOfAnUnsavedFileAsks() {
        var layout = MainAreaLayout()
        let a = layout.open("file:/a")
        let b = layout.open("file:/b", at: .split(a, .right))
        let unsaved: Set<String> = ["file:/a"]
        #expect(UnsavedChanges.needsDecision(closing: a, in: layout, unsaved: unsaved) == "file:/a")
        #expect(UnsavedChanges.needsDecision(closing: b, in: layout, unsaved: unsaved) == nil)
    }

    @Test func promptsNameTheFiles() {
        #expect(UnsavedChanges.prompt(for: [], scope: .app) == nil)
        let one = UnsavedChanges.prompt(for: ["Lexer.swift"], scope: .view)
        #expect(one?.message == "Do you want to save the changes you made to Lexer.swift?")
        #expect(one?.saveTitle == "Save")
        let two = UnsavedChanges.prompt(for: ["Lexer.swift", "Tokens.swift"], scope: .app)
        #expect(two?.message == "Do you want to save the changes to 2 files before quitting?")
        #expect(two?.saveTitle == "Save All")
        #expect(two?.information.hasPrefix("Lexer.swift, Tokens.swift") == true)
        let window = UnsavedChanges.prompt(for: ["a", "b", "c"], scope: .window)
        #expect(window?.message.hasSuffix("before closing this window?") == true)
    }
}
