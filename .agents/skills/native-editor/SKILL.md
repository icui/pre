---
name: native-editor
description: Implement native macOS workspace windows, document editing, or keyboard and accessibility behavior.
---

Route menu actions through the focused window and active buffer. Use standard open panels, sidebar selection, toolbar items and responder-chain commands. Verify Command-S, Command-Z and Find with focus in the editor and with another window active.

Keep the AppKit text view stable across SwiftUI updates. Apply incremental highlighting without replacing the whole string, resetting selection, interrupting marked text or adding undo entries. Before writing, compare the buffer’s last known disk revision with the file. Exercise an agent editing the same file while the buffer has unsaved work.
