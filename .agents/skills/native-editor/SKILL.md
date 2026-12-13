---
name: native-editor
description: Use when implementing workspace windows, the smart-entry sidebar and unified input box, main-area panes, splits and popups, the text view, saving and disk sync, highlighting, menus, settings, or keyboard and accessibility behavior.
---

Follow the native behavior checklist in the plan's goal and the layout in DESIGN.md (one sidebar of smart entries plus the main area; no tabs). Prefer the system control over a custom one: `NSOpenPanel`, source-list sidebar, `NSTextFinder`, `NSDocument`-style edited state and close prompts. Route menu actions through the focused window and active buffer via the responder chain or focused scene values. Verify Command-S, Command-Z and Find with focus in the editor and with another window active.

In a scrolling popover with fixed controls, use SwiftUI's `safeAreaBar(edge:)` for the stationary controls and `contentMargins(_:_:for: .scrollContent)` for endpoint spacing—except when a bottom `safeAreaBar` is present, where `.contentMargins(.bottom, …, for: .scrollContent)` inflates the bottom bar's height upward (use `.padding(.bottom, …)` on the inner scroll content instead). A soft scroll edge needs a bar at the edge where rows pass under it. Check both endpoints and an intermediate position in the bundle, including the scrollbar and the first and last controls.

Placement rules (fixed layout with blank slots and LRU replacement, utilities as popups, drop zones, one place at a time) live in `EditorCore` (`MainAreaLayout`, `MainAreaState`, `SplitGeometry`) with tests; the app only renders them. Entries open in panes, except utilities (`SmartEntry.Kind.isUtility`: Find, Settings, Help), which open as popups when chosen by name (sidebar row, Go menu, ⌘L, their own command: `open(_:asConfigured: true)`) unless `sidebar.utilitiesOpenAsPopups` is off. Links and list rows inside a view go through `WorkspaceWindowModel.openLink` (popup by default; pass `placement: .forClick` from lists so ⌥ opens a pane and ⌘ a split). Arrow-key sidebar selection replaces the focused pane in place. Every new entry kind also needs an SF Symbol with a `.fill` variant if it can open in a pane (open panes render `.symbolVariant(.fill)`), a context-menu equivalent for each gesture, and a menu bar route if it is persistent. A new dynamic sidebar category that can pile up (recent files, folders, past terminals, commits, past chats) needs a configurable visible count: a `sidebar.visible…` setting in `SettingsSchema` (workspace scope, `-1` for no limit) passed as its `DynamicSidebarGroup` limit in `sidebarList(source:)` (`SidebarCloseUI.swift`), a `SettingIntStepperRow` in Settings › Sidebar (`sidebarSections` in `SettingsView.swift` lists these rows by hand; a schema descriptor alone doesn't show one), the default in `docs/help/06-settings.md`, with entries over the limit still searchable from the unified input box. Main-area state for the main folder is `.pre/main-area.json`; change its `version` when the format changes incompatibly.

Just type: a printable keystroke (no ⌘ or ⌃) that no focused pane handled focuses the unified input box and is delivered to its field editor as the original event, so dead keys and input-method composition survive. Handle it as the last responder, not a key monitor, so the editor, terminal and views with single-key shortcuts keep their keys; read-only text views must pass typed characters on instead of beeping. Esc returns focus to where it was. See DESIGN.md §5 and plan step 10.

⌘L is the only input-box shortcut (the human wants Just type to be the habit). ⌘K is Edit › Clear Screen, bound in the terminal scope.

Keybindings are scoped (`KeyScope`, `KeyContext`, `CommandRegistry` in `EditorCore`): the focused control (editor, terminal, input box, sidebar; `WorkspaceWindowModel.keyFocusScope` from the first responder), then the focused pane's kind (explorer, find, changes, settings), then global; the person's bindings beat built-in ones on the same key and scope. Menus read `window.commands.menuShortcut(command)`, so an item shows and answers to the shortcut in effect where focus is. A menu item shows one shortcut; `KeybindingDispatch` (a local key monitor for ⌘/⌃ keys) runs the rest through `WorkspaceWindowModel.perform(_:)`. SwiftUI menu items have no AppKit action (`action == nil`, so `isEnabled` reads false) and can't be triggered with `NSMenu.performActionForItem` or a replayed key equivalent; call the model instead, and add new commands to `perform(_:)`. ⌘L discovers every available `EditorCommand` through `searchableCommands`. Define availability in `available(_:entry:terminalFocused:)` and use `windowCommandButton` for ordinary window menus. SwiftUI `List`s (sidebar, explorer) do type-to-select, which selects and opens a matching row, so they forward typed text with `NSEvent.forwardToUnifiedInput()` from `onKeyPress` (or `.forwardReadOnlyTyping()`); do the same for any new focusable list or grid.

Every Esc in the sidebar or main area calls `WorkspaceWindowModel.escape()` (via `KeybindingDispatch` unless a control owns Escape itself—terminal, unified input box, IME composition, `EditorFindBar`, or an `OccludableTextField` with `handlesEscape`): revealed swipe-close actions cancel first, then an open popup closes; otherwise pane focus clears (`isPaneFocused = false`) and the keys go to the window (`makeFirstResponder(nil)`), while `layout.focusedPane` stays. The pane's focus border follows `WorkspaceWindowModel.hasFocusBorder(pane:controller:)` (`isPaneFocused` while neither the sidebar, input box, nor a popup holds focus), shared by both occupied panes and empty pane slots.

Blank clicks in the sidebar, main canvas, and title bar also call `WorkspaceWindowModel.escape()`. For the sidebar, hit-test the window's content view and check the native list's `NSTableView.row(at:)`. Consume mouse-downs over empty list space because the outline can take focus back after a next-run-loop focus reset. Row and scrollbar presses still go to AppKit.

Keep the AppKit text view stable across SwiftUI updates; do not recreate it when state changes. Apply incremental highlighting through temporary or storage attributes without replacing the string, resetting selection, interrupting marked text or adding undo entries. Disable smart quotes, dashes and autocorrection for code.

Before writing, compare the buffer's last known disk revision with the file. Watch the workspace for changes made by agents, tasks, Git and other apps. Exercise an agent editing the same file while the buffer has unsaved work.

UI is checked in the app bundle from `scripts/build-app.sh`, not `swift run`, because bundle identity affects menus, restoration and permissions. Scripts can drive clicks, keys and synthetic swipes (`references/driving-and-capture.md`), but not physical trackpad feel or window dragging; state which interactions need a human to confirm.

- Don't use `@State` (or `@Observable`) in `Pre`: the Command Line Tools have no SwiftUI macro plugin, so the build fails with "plugin for module 'SwiftUIMacros' not found". Keep view-local state in a small `ObservableObject` held with `@StateObject` (for example `ProposalDetailText.Expansion`, `HoverState`).
- To focus a text field when a popup or pane opens (for example the Settings filter after ⌘,), use `FindSearchField` with a `focusRequest` bumped in `onAppear`; it calls `window.makeFirstResponder`. Setting a SwiftUI `@FocusState` from `onAppear` (even on the next run-loop turn) didn't take there, and the keys went to the unified input box.
- Chat display equations are KaTeX snapshots from one hidden `WKWebView` (`KaTeXRenderer`). `takeSnapshot` comes back blank for anything WebKit hasn't painted, so the web view lives in a borderless window far off screen. Load every `document.fonts` face before measuring: KaTeX's fonts load lazily, and `document.fonts.ready` can resolve before the large delimiter fonts (∫, ∑, brackets) are requested, which leaves those symbols missing.
- SwiftUI `.textSelection(.enabled)` selects within one `Text` only, so a stack of `Text` views can't be selected across. Chat reply prose (paragraphs, headings, list items and display equations) is therefore one read-only `NSTextView` per run (`ChatProseText`, TextKit 1, sized in `sizeThatFits`); KaTeX images are `NSTextAttachment`s scaled to the width there and tagged with their LaTeX for Copy, with list indents as paragraph styles and quote bars drawn in `drawBackground`. Its Copy writes plain text plus RTF through `RichTextCopy` (colors removed, Helvetica/Menlo, real `NSTextList`s), because NSTextView's own rich copy carries the Dark Mode text colour into other apps. SwiftUI's selectable `Text` has the same problem and no override, so `RichTextCopy.install` rewrites the pasteboard between `NSMenu.willSendAction`/`didSendAction` for `copy:` (both fire for ⌘C and the menu). To drag-select in a check, use `scripts/pointer.swift drag` and recapture first: the transcript's scroll position changes between launches.

Keep adjacent View menu items in the same SwiftUI `CommandGroup(after: .sidebar)`. A later separate group landed below Enter Full Screen in Pre Dev.

## Verifying UI on a budget

Screenshots are the slowest and most expensive way to check the app: every image stays in the agent's context. Past sessions spent 50–190 images and hundreds of commands on a single polish step with a handful of edits.

- Prefer numbers to pictures. Log frames and state (`SwipeDebug`, `-PreSwipeDebug`), read values with System Events, and compare bitmaps in a script (see `references/driving-and-capture.md`). Look at an image to confirm a result, not to search for it.
- Crop every capture to the area under change: `scripts/capture-window.sh out.png x,y,w,h` (window points, top-left origin). Read each image once; don't reopen earlier captures.
- Stop after three build-and-look rounds on the same visual problem. Record what was tried and measured under needs-human-check in the plan's Current state and ask the human. Motion, gesture feel and "does it look right" are the human's call and take them seconds at the Mac.

## References

Read only the file for the area you are changing.

- `references/toolchain-and-titlebar.md`: Command Line Tools and SwiftUI macro limits, title bar, toolbar, unified input box, sidebar list spacing.
- `references/driving-and-capture.md`: scripts for clicks, swipes, scrolling, menus, open panels and sheets; frame-by-frame animation capture; the human's running Pre.
- `references/sidebar-swipes-popups.md`: swipe gestures, popups and their animation, sidebar selection, separator and swipe-close.
- `references/windows-and-explorer.md`: windows per folder, restoration, menu routing, the explorer list.
- `references/splits-and-drag.md`: pane cards, drag and drop, shared AppKit views, cursors.
- `references/text-saving-disk.md`: the text view, Find, saving, undo, close prompts, encodings, the folder watcher and highlighting.

Add new findings to the matching reference file, not to this one.

## Text field paste

SwiftUI `TextField` (including `axis: .vertical`) edits through its own private `_SystemTextFieldFieldEditor`, not the window's field editor, so `windowWillReturnFieldEditor` and an `NSTextView` subclass can't extend its Paste (tried and removed for chat image paste). Intercept ⌘V in `KeybindingDispatch`'s local key monitor instead (images, and formatted text as Markdown through `insertText` on the focused field editor); the Edit › Paste menu item stays text-only.
