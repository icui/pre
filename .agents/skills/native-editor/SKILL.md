---
name: native-editor
description: Use when implementing workspace windows, the sidebar, tabs, the text view, saving and disk sync, highlighting, menus, settings, or keyboard and accessibility behavior.
---

Follow the native behavior checklist in PLAN.md. Prefer the system control over a custom one: `NSOpenPanel`, source-list sidebar, toolbar items, `NSTextFinder`, the `Settings` scene, `NSDocument`-style edited state and close prompts. Route menu actions through the focused window and active buffer via the responder chain or focused scene values. Verify Command-S, Command-Z and Find with focus in the editor and with another window active.

Keep the AppKit text view stable across SwiftUI updates; do not recreate it when state changes. Apply incremental highlighting through temporary or storage attributes without replacing the string, resetting selection, interrupting marked text or adding undo entries. Disable smart quotes, dashes and autocorrection for code.

Before writing, compare the buffer's last known disk revision with the file. Watch the workspace for changes made by agents, tasks, Git and other apps. Exercise an agent editing the same file while the buffer has unsaved work.

UI is checked in the app bundle from `scripts/build-app.sh`, not `swift run`, because bundle identity affects menus, restoration and permissions. Coding agents cannot click through the app; state which interactions need a human to confirm.

## Toolchain and layout findings

- With the Command Line Tools and the macOS 27.2 SDK, SwiftUI's `@State` is a macro and the SwiftUI macro plugin is missing, so `@State` fails to compile ("plugin for module 'SwiftUIMacros' not found"). `@StateObject`, `@ObservedObject`, `@FocusState`, `@AppStorage`, `@Binding` and `@Environment` work. Keep view state in an `ObservableObject` held by `@StateObject`, as Popover does. Avoid `@Observable`/`#Preview` until checked.
- Sidebar overflow: the unified input box is attached with `.safeAreaBar(edge: .bottom)` on the sidebar `List`, so rows scroll under it and the last row stops above it. The default soft scroll-edge effect lets row text show through a translucent box; use `.scrollEdgeEffectStyle(.hard, for: .bottom)` and an opaque box background.
- Seeing the UI: `scripts/capture-window.sh` captures the Pre window with `screencapture -l` (needs Screen Recording for the terminal); `swift scripts/scroll-sidebar.swift <lines>` posts scroll-wheel events over the sidebar (needs Accessibility). Both worked from this Mac's terminal on 2026-11-21.
