---
name: native-editor
description: Use when implementing workspace windows, the sidebar, tabs, the text view, saving and disk sync, highlighting, menus, settings, or keyboard and accessibility behavior.
---

Follow the native behavior checklist in PLAN.md. Prefer the system control over a custom one: `NSOpenPanel`, source-list sidebar, toolbar items, `NSTextFinder`, the `Settings` scene, `NSDocument`-style edited state and close prompts. Route menu actions through the focused window and active buffer via the responder chain or focused scene values. Verify Command-S, Command-Z and Find with focus in the editor and with another window active.

Keep the AppKit text view stable across SwiftUI updates; do not recreate it when state changes. Apply incremental highlighting through temporary or storage attributes without replacing the string, resetting selection, interrupting marked text or adding undo entries. Disable smart quotes, dashes and autocorrection for code.

Before writing, compare the buffer's last known disk revision with the file. Watch the workspace for changes made by agents, tasks, Git and other apps. Exercise an agent editing the same file while the buffer has unsaved work.

UI is checked in the app bundle from `scripts/build-app.sh`, not `swift run`, because bundle identity affects menus, restoration and permissions. Coding agents cannot click through the app; state which interactions need a human to confirm.

## Toolchain and layout findings

- Bare `swift test` with the Command Line Tools (Swift 6.4.2, default build system) fails on about half of incremental runs: the compiler isn't given the Swift Testing macro plugin. `scripts/test.sh` adds `-Xswiftc -plugin-path` for `.../host/plugins/testing` and passed 5 of 5 runs. `--build-system native` can't find `Testing` at all. `scripts/build-app.sh` builds in `.build/app` to keep its `--sdk` release build separate from debug and test builds.

- With the Command Line Tools and the macOS 27.2 SDK, SwiftUI's `@State` is a macro and the SwiftUI macro plugin is missing, so `@State` fails to compile ("plugin for module 'SwiftUIMacros' not found"). `@StateObject`, `@ObservedObject`, `@FocusState`, `@AppStorage`, `@Binding` and `@Environment` work. Keep view state in an `ObservableObject` held by `@StateObject`, as Popover does. Avoid `@Observable`/`#Preview` until checked.
- Sidebar overflow: the unified input box is attached with `.safeAreaBar(edge: .bottom)` on the sidebar `List`, so rows scroll under it and the last row stops above it. The default soft scroll-edge effect lets row text show through a translucent box; use `.scrollEdgeEffectStyle(.hard, for: .bottom)` and an opaque box background.
- Seeing the UI: `scripts/capture-window.sh` captures the Pre window with `screencapture -l` (needs Screen Recording for the terminal); `swift scripts/scroll-sidebar.swift <lines>` posts scroll-wheel events over the sidebar (needs Accessibility). Both worked from this Mac's terminal on 2026-11-21.
- Toolbar items: `.sharedBackgroundVisibility(.hidden)` on a `ToolbarItem` removes the macOS 26 glass capsule. A toolbar item on the `NavigationSplitView` sidebar column stays beside the traffic lights when the sidebar collapses, so one custom toggle covers both states. To right-align it while the sidebar is shown, keep `ToolbarSpacer(.flexible, placement: .primaryAction)` before it unconditionally. When collapsed, the spacer has no room. Adding or removing the spacer by `columnVisibility` makes the button jump at the start of the collapse. `.toolbar(removing: .sidebarToggle)` keeps View › Toggle Sidebar (⌃⌘S) working. `.windowToolbarStyle(.unifiedCompact)` gives a title bar of about 40 pt.
- Driving the UI: `swift scripts/pointer.swift move|click x y` (window-relative points) and `osascript -e 'tell application "System Events" to keystroke …'` both work from this terminal.
- Sidebar `List` rows keep about a full row's minimum height (`defaultMinListRowHeight` doesn't shrink them), and each row clips drawing that's offset outside it. For a tight divider between groups, use the list's own separator on one row: `.listRowSeparator(.visible, edges: .bottom)` (hide it on the rest), plus `.alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }` to start it at the icon. It adds no height but hides while an adjacent row is selected. A `Divider` row costs a full row; a section header holding a line is just as tall.
- Group spacing in the sidebar `List` comes in fixed steps: none (row separator), the section gap (about 13 pt, where nothing can be drawn), or a full row. `sidebarRowSize` on a single row has no effect. Anything in between is padding inside the neighboring rows, which their selection highlight covers.

## Sidebar swipes (spike, 2026-11-21)

- Two-finger swipes arrive as phased `scrollWheel` events, not drags. Once the sidebar `List`'s scroll view receives `began`, the rest of that gesture bypasses `NSEvent` local monitors (responsive scrolling). To claim horizontal swipes, hold back `began` and the following events until the axis is decided. If vertical, replay them to the `NSScrollView` with `scrollWheel(with:)`. See `SwipeController`.
- Row frames from `onGeometryChange { $0.frame(in: .global) }` inside list rows are in window coordinates (top-left origin, matching a flipped `contentView`). They cover the row's content, about 21 pt on a 32 pt pitch, so hit-test by nearest center.
- An overlay on the window root with `.ignoresSafeArea()` shares those coordinates, so a popup can start exactly at a row's frame. Lay out popup content at its final size and scale it with the card (`scaleEffect(anchor: .topLeading)` inside a clipped frame), so it reads as one object growing and never reflows.
- A copy of a sidebar row drawn outside the list doesn't match it: the list styles labels itself (bigger icon in a wider box) only with the default label style, and a custom `LabelStyle` or a `foregroundStyle` on the whole label drops the sidebar's icon tint. Keep the list's default style and give only the copy measured metrics (`SmartEntryLabelStyle`: 17 pt icon in a 24 pt box, 5 pt spacing, shifted 1 pt right of the reported row frame, at the default sidebar size). Calibrate against a frame held mid-gesture (`swipe.swift … 8 0 4 --no-end`), not one from a spring, which overshoots. Sidebar icons get vibrancy, a wide-gamut blue no system color or blend mode reproduces outside the list. Measure matches with `NSBitmapImageRep` pixel extents rather than by eye.
- On the shared-row experiment, a plain SwiftUI HStack inside the native List can read `backgroundProminence` to distinguish white foreground on the active selection from an accent icon on the grey selection. The overlay receives the source emphasis captured before the List selection is masked. With explicit shared typography, selected Workspaces measured 156 pixels wide at rest and in the 8-point swipe capture at 2×. Its one-pixel movement was uniform across glyphs.
- A gesture-driven transform: let the swipe set a plain `Double` fraction directly (no animation) and derive every visual property from it; only the release animates it. The `scripts/swipe.swift --no-end` mode captures any intermediate frame. Chaining two `--no-end` runs starts a new gesture, so capture one distance per gesture.
- `withAnimation(_:completion:)` didn't fire reliably for `@Published` changes here; schedule cleanup after the animation duration.
- `scripts/swipe.swift` posts phased trackpad-style gestures that reach monitors and SwiftUI. They do not scroll the sidebar `NSScrollView`, even with no monitor, so verify vertical scrolling on a real trackpad.
- Space around a group separator in the native sidebar list can't come from the rows next to it: padding makes them taller, and so is their selection highlight. Separate the groups with `Section`s (about 13 pt gap, uniform rows) and draw the line from an `.overlay` on the `List`, at the midpoint of the two rows' reported global frames. Rows scrolled out of view stop reporting and get `onDisappear`; follow the remaining row at the last known gap, and hide the line when both are gone or it is under the toolbar or input box. The native row separator also disappears next to a selected row; the drawn one doesn't.
- Synthetic `CGEvent` clicks created without a source inherit the current modifier state. Set `flags = []`, or a stray Control turns a click into a context-menu click (`scripts/pointer.swift` does this). `scripts/scroll-sidebar.swift` posts in 10-line steps, so anything under 10 lines sends nothing.


## Windows, folders and the explorer (step 1b, 2026-11-21)

- `WindowGroup(id:for: URL.self)` gives one window per folder. `openWindow(id:value:)` with a folder a window already presents brings that window forward instead of opening a second one, even when the value was set through the scene's binding. Window restoration brings each window back with its folder. Restoration only happens with "Close windows when quitting an application" off; launch with `--args -NSQuitAlwaysKeepsWindows YES` to test it.
- `@FocusedObject` with `.focusedSceneObject(_:)` works with the Command Line Tools and routes menu commands to the key window's model. `@Entry` and `@State` are macros, so don't use them.
- In a SwiftUI `List`, nested `DisclosureGroup`s with programmatic `isExpanded` bindings drew a stale row over another row after collapsing and re-expanding (macOS 27.2). The explorer uses a flat `List` of `FileOutline.rows` with chevrons it draws itself. `.onKeyPress(.leftArrow/.rightArrow)` on that `List` receives the arrow keys, and `.contextMenu(forSelectionType:primaryAction:)` gives double-click and Return.
- `URL` equality counts a directory's trailing slash. `contentsOfDirectory` adds it, but `appending(path:)` doesn't. Key file URLs with `FileNode.canonical(_:)`.
- In new windows (every one after the first), `navigationSplitViewColumnWidth(min:ideal:max:)` alone gave the sidebar 144 pt. Adding `.frame(minWidth: 200, idealWidth: 240)` raises that to 200 pt, the minimum, not the ideal.
- Driving `NSOpenPanel` from a script: ⌘O, ⇧⌘G, type the path, Return (go to the folder), Return (Open). Menus can be read and clicked through System Events (`menu item "Beta" of menu 1 of menu item "Open Recent" of menu "File" of menu bar 1`).
- Context menus on sidebar rows: `swift scripts/pointer.swift rightclick x y`, then straight away `click menu item "…" of menu 1 of outline 1 of scroll area 1 of group 1 of splitter group 1 of group 1 of window "<title>"` through System Events. Querying `entire contents` in between closes the menu.
- `#expect` can't contain mutating calls, and a key-path closure such as `allSatisfy(\.isPersistent)` makes the macro report "call can throw". Assign the result to a constant first.
- An `NSViewRepresentable` that reports its window from `viewDidMoveToWindow` must ignore `nil`. When SwiftUI rebuilds the tree (a title or `navigationDocument` change), the old view detaches after the new one attaches, and a `nil` report then wins. Keep the receiver's window reference weak instead.
- Boolean user defaults set by launch argument (`-Key NO`) arrive as strings: `object(forKey:) as? Bool` is nil, but `bool(forKey:)` parses them. For on-by-default flags, use `object(forKey:) == nil || bool(forKey:)`.

## Text view (step 2a, 2026-11-21)

- SwiftUI's default Edit menu has no Find items, so `NSTextView.usesFindBar` alone leaves ⌘F dead. Add a `CommandGroup` (`FindCommands`) that sends `performTextFinderAction(_:)` with an `NSMenuItem` tagged with the `NSTextFinder.Action` down the responder chain.
- A hand-built TextKit 1 `NSTextView` draws black text in dark mode unless `textColor` is set to `NSColor.textColor`.
- Keep the `NSScrollView`/`NSTextView` per buffer and hand the same one back to the `NSViewRepresentable`: selection, scroll position and undo then survive switching entries.

## Splits and drag and drop (step 2b, 2026-11-21)

- Synthetic `leftMouseDragged` events start a SwiftUI/AppKit drag only if they set `mouseEventDeltaX/Y`, `mouseEventPressure` and `mouseEventClickState`, and move in small steps. `scripts/pointer.swift drag` does this.
- Give drags that land on views containing an `NSTextView` a custom UTType (declared in `Info.plist`), or the text view takes plain-text drops itself.
- An `NSViewRepresentable` that reparents a shared AppKit view (a buffer's scroll view) must let only the instance that has joined a window claim it: `HSplitView`/`VSplitView` build extra containers. Don't put an autoresizing mask on a container that starts at zero size; size it in `layout()`.
- Mouse-down inside AppKit content never reaches SwiftUI tap gestures. To focus a view on any click, use a local `leftMouseDown` monitor on a background `NSView` that hit-tests its bounds.
- As of 2026-11-21 (macOS 27.2.1), the phased scroll events from `scripts/swipe.swift` aren't delivered to the app, while the plain ones from `scroll-sidebar.swift` are. Swipe gestures need a real trackpad until this is solved. Also make sure Pre is frontmost (`tell application "System Events" to set frontmost of process "Pre" to true`) before posting events.
- `log stream` is shadowed by a zsh builtin; use `/usr/bin/log`.

- A sidebar List may track row selection throughout a drag from an unselected row. Verify the actual split and the entry title after consecutive drags. A row-local AppKit view can claim an ordinary left press, open on release or start an NSDraggingSession after movement, while leaving context clicks and scroll events to the list.
