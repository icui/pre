---
name: native-editor
description: Use when implementing workspace windows, the smart-entry sidebar and unified input box, main-area views, splits and popups, the text view, saving and disk sync, highlighting, menus, settings, or keyboard and accessibility behavior.
---

Follow the native behavior checklist in PLAN.md and the layout in DESIGN.md (one sidebar of smart entries plus the main area; no tabs; status bar and toolbar deferred). Prefer the system control over a custom one: `NSOpenPanel`, source-list sidebar, `NSTextFinder`, the `Settings` scene, `NSDocument`-style edited state and close prompts. Route menu actions through the focused window and active buffer via the responder chain or focused scene values. Verify Command-S, Command-Z and Find with focus in the editor and with another window active.

Placement rules (default first-open location, remembered location, drop zones, one place at a time) live in `EditorCore` (`MainAreaLayout`, `MainAreaState`, `SplitGeometry`) with tests; the app only renders them. Every new entry kind needs a default location, a context-menu equivalent for each gesture, and a menu bar route if it is persistent. Main-area state for the main folder is `.pre/main-area.json`; change its `version` when the format changes incompatibly.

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
- Use the same `SmartEntryRow` inside the native List and in the popup overlay so glyph spacing, icon placement and badge layout agree. The List supplies keyboard selection and draws the resting highlight. Read `backgroundProminence` for ordinary selected rows. Use neutral foreground colors for the popup row and its floating label.
- To check typography, compare title pixels in a resting capture and a held opening frame (`swift scripts/swipe.swift 62 90 8 0 4 --no-end` on the minimal fixture's second row, Changes since Workspaces was removed). Measure width separately from position. At 2× on macOS 27.2.1 the shared Workspaces title spanned 156 pixels in both frames, with each glyph moving one pixel. The previous native-label replica needed an empirical −0.3 pt correction for selected titles (Home 71 px in both renders, Workspaces 152 vs. 151 px). SwiftUI’s internal cause was never established.
- A gesture-driven transform: let the swipe set a plain `Double` fraction directly (no animation) and derive every visual property from it; only the release animates it. The `scripts/swipe.swift --no-end` mode captures any intermediate frame. Chaining two `--no-end` runs starts a new gesture, so capture one distance per gesture.
- Release a held `--no-end` gesture with `swift scripts/swipe.swift <x> <y> end`.
- An 8-point held swipe can stay below the axis decision: the debug log shows `began hit=…` and changed events but no popup. 32 points over 8 steps (`swift scripts/swipe.swift <x> <y> 32 0 8 --no-end`) reliably shows the opening frame.
- To exercise the transition from accent to gray, click a sidebar row before swiping its pane header left. Clicking an editor first already makes the native selection gray.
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
- An `NSViewRepresentable` that reparents a shared AppKit view (a buffer's scroll view) must let only the instance that has joined a window claim it: SwiftUI can build extra containers (first seen with `HSplitView`/`VSplitView`, which the card layout has since replaced). Don't put an autoresizing mask on a container that starts at zero size; size it in `layout()`.
- Mouse-down inside AppKit content never reaches SwiftUI tap gestures. To focus a view on any click, use a local `leftMouseDown` monitor on a background `NSView` that hit-tests its bounds.
- Early in step 2b the phased events from `scripts/swipe.swift` didn't reach the app (nothing in `/tmp/pre-swipe.log` with `-PreSwipeDebug YES`), while plain `scroll-sidebar.swift` events did. Later 2b follow-ups drove swipes with it again in a fresh `open -n build/Pre.app --args -PreSidebarFixture minimal` launch after clicking a row first. If the debug log stays empty, make Pre frontmost (`tell application "System Events" to set frontmost of process "Pre" to true`) and click in the window before posting. Physical-trackpad feel still needs a human.
- `log stream` is shadowed by a zsh builtin; use `/usr/bin/log`.

- A sidebar List may track row selection throughout a drag from an unselected row. Verify the actual split and the entry title after consecutive drags. A row-local AppKit view can claim an ordinary left press, open on release or start an NSDraggingSession after movement, while leaving context clicks and scroll events to the list.
- Panes and popups share one card (`EntryCard` in `PopupLayer.swift`), identified by entry ID in one window-wide ForEach, with pane frames from `SplitGeometry`, so layout changes animate instead of rebuilding views. Pane headers and sidebar rows share `EntryDragPointer` for dragging; give a close button its own hit area so it doesn't start a drag.
- During an in-app drag, `NSPasteboard(name: .drag)` holds the payload synchronously, so a `DropDelegate` can read the dragged entry in `dropUpdated` (its `DropInfo` item providers only load asynchronously).

## Saving and close prompts (step 2c, 2026-11-21)

- `CommandGroup(replacing: .saveItem)` removes File › Close and Close All too. Pre replaces it on purpose: ⌘W is Close View (popup, then focused view, then the window) and ⇧⌘W is Close Window, in `CloseAndSaveCommands`.
- Don't close a window from inside a sheet's completion handler: the sheet is still attached and `performClose` is refused. Dispatch the close to the next run-loop turn.
- A SwiftUI `List` (and other non-text responders) gets its undo manager from the hosting view, never from `windowWillReturnUndoManager`. To make ⌘Z reach a file with a per-buffer undo manager while the sidebar has focus, replace `.undoRedo` (`UndoCommands`). The replaced items lose dynamic titles such as "Undo Typing".
- SwiftUI has no window-should-close hook. `WindowCloseGuard` replaces `window.delegate` with a proxy that answers `windowShouldClose` and forwards every other selector to SwiftUI's delegate (`responds(to:)` plus `forwardingTarget(for:)`). Keep a strong reference, because `delegate` is weak. After the person decides, set an approval flag and call `performClose`.
- `@NSApplicationDelegateAdaptor` with `applicationShouldTerminate` and a `runModal` alert catches ⌘Q and AppleScript `quit`. The AppleScript call blocks until the alert is answered.
- Per-buffer undo: return the buffer's own `UndoManager` from `NSTextViewDelegate.undoManager(for:)`.
- Sheets aren't in `scripts/capture-window.sh` images. Read them with System Events (`value of static texts of sheet 1 of window "<title>"`) or a full `screencapture -x`. NSAlert on macOS 27 stacks the buttons vertically: Save, Don't Save, Cancel.
- An overlay on the sidebar `List` gets a frame that already starts below the toolbar (`minY` 40) and still reports a 40 pt top `safeAreaInsets`. Count the toolbar once: compare window y against `max(frame.minY, safeAreaInsets.top)`. Log values with `SwipeDebug` before guessing at layout bugs.
- Never drive the UI alongside the human's running Pre: `open build/Pre.app` brings their copy forward, and a copy started with `open -n` may show no window, so keystrokes reach their copy. Quit it first with `osascript -e 'tell application "Pre" to quit'`. The human has given standing permission for this (2026-11-21), so don't ask.

## One place at a time (step 2d, 2026-11-21)

- A buffer's scroll view can be hosted by two `FillView`s during a handoff (a popup and its returning pane). Let the container that joined the window last claim it, let a layout pass reclaim only an orphaned view, and when the owner leaves the window, hand the view to another live container. Without the handback, the returning pane stayed blank after the popup closed.
- When the window body's modifier chain is near the type checker's limit, attach a new `onChange` to a child (the detail column) instead of adding it to the body.
- Popup semantics (decided 2026-11-21): dismissing a popup closes it; Expand (button, ⌘Return, or a right swipe on the popup header or anywhere outside it) turns it into a view. A left swipe on a pane header makes it a popup. An open pane’s sidebar row ignores right swipes. A swipe released before the popup opens cancels it and restores the pane. Keep the rule in `MainAreaState` (`openPopup`, `closePopup`, `expandPopup`, `cancelPopup`).
- A release animation that starts at the fingers' speed is lost if anything starts a second animation on the same value in the same turn. Model observers that react to the change (an `onChange` that "also dismisses") are a common cause. Make dismissal idempotent (`Popup.isDismissing`), and check `-PreSwipeDebug` for duplicate `dismiss` lines when a flick feels laggy but a slow swipe doesn't.


- Sidebar swipe hit-testing uses the mounted AppKit row overlays converted into window coordinates. In a newly opened workspace the List can reuse rows without another geometry callback. Querying the visible row views at gesture time also follows scrolling.
