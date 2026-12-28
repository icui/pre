# Quick Start

Pre gives each workspace folder one window for editing files, chatting with local coding agents, running terminals and build tasks, reviewing Git diffs, and tracking a project plan. Press **⇧⌘O** (or drag a folder from Finder onto Pre) to open a workspace.

## Smart entries and single-location placement

Everything in the left sidebar is a **smart entry**: folders, files, chats, terminals, build tasks, **Changes**, **Plan**, **Find**, **Settings**, and **Pre Help**. Pinned entries stay above the divider; dynamic recent entries sit below it and update as you work.

Pre has no tab bar. Instead, each entry lives in **one place at a time**:

- **In a pane** — docked in the main area.
- **In a popup** — floating above the panes.
- **In the sidebar only** — minimized or closed, ready to reopen.

Clicking an entry that is already visible focuses it rather than opening a duplicate.

## Popups vs. panes

**Panes** tile the main area in a fixed layout that only changes when you drag to a pane edge or use **View → Layout** split commands. By default, **Utilities** (Find in Files, Settings, Help) open as a **Popup** (turn off **Settings → General → Panes → Open Utilities as Popups** to treat them like other entries). Everything else replaces the pane in a single-pane window; in a split layout, it opens in an empty slot or provisional (*italic*) pane, and opens as a **Popup** once every pane is permanent so your splits stay intact.

**Popups** float over your panes for a quick look—Settings (**⌘,**), History (**⌘Y**), Pre Help, or any entry you peek at—without disturbing your splits. Opening a link from inside a popup stacks a new popup in front of it; earlier popups scale down and step upward behind it. Press **Esc** (or click the backdrop) to dismiss the top popup, click a peeking card behind it to jump back, or press **⌘Return** to expand the top popup into a pane.

| Action | Shortcut |
| --- | --- |
| Dismiss a popup | `Esc` |
| Expand a popup into a docked pane | `⌘Return` |
| Minimize a pane or popup to the sidebar | Click **−** or pinch in |

## Trackpad gestures

Every gesture also has a keyboard, menu, or right-click equivalent.

| Gesture | Where | Result |
| --- | --- | --- |
| Swipe right | Sidebar row | Open the entry as a popup |
| Swipe right / left | Popup title bar or outside popup | Expand popup into a pane / minimize to sidebar |
| Swipe left | Pane title bar | Float the pane as a popup |
| Swipe left | Sidebar row | Close or hide the entry (asks on live work; **⌘Z** undoes), or unpin one you pinned |
| Pinch in | Over a pane or popup | Minimize into its sidebar row |
| Two-finger swipe right / left | Inside a pane body | Go back / forward in pane history (scrolls wide content to its edge first) |

## Drag to split and drag to sidebar

- **Split a pane**: drag any entry from the sidebar—or any file or folder from **Projects**—onto the left, right, top, or bottom edge of a pane. Drop in the middle of a pane to replace what it shows. Dragging a file out of a popup (such as a folder’s file list) hides the popup so you can see the panes behind it. Dropping on a pane closes the popup. If you press Esc or drop somewhere else, the popup comes back.
- **Pin**: drag a file or folder from **Projects**, or drag a pane’s title bar, into the sidebar. Release in the pinned section to pin it after the other pinned entries, or drop anywhere in the lower section to move it to the top of the dynamic list. To pin an entry already in the sidebar, point at its icon and click the pin.

## Close (×) vs. Minimize (−)

A pane header has two buttons that do different things:

| Control | What happens |
| --- | --- |
| **×** (Close / **⌘W**) | Ends what the pane shows. A terminal exits, an active chat finishes and moves to past chats, a running task stops and clears its output, and utilities (Projects, Changes, Find, Settings, Help) start fresh next time. Pre asks first if there are unsaved edits or running work. Press **⇧⌘T** to reopen the last closed pane. |
| **−** (Minimize to Sidebar) | Puts the pane away without stopping or resetting anything. A live shell, running chat, or scroll position stays active in its sidebar row. |

Closing a **popup** with **Esc** or **×** only dismisses the popup; it does not end a live chat or terminal.

## Unified input (⌘L) and context-sensitive ⌘N

Press **⌘L**—or simply start typing when no editor or text field has focus—to use the command bar in the title bar.

| Type | What it does |
| --- | --- |
| `MainArea.swift` or `Sources/Pre/` | Open a file, folder, or sidebar entry |
| `/add reference` | Search commands available in this window |
| `:42:5` | Jump to line 42, column 5 in the active file |
| `$ git status` | Run a command in a new terminal |
| `help worktrees` | Jump straight to a Pre Help topic |
| `Tab` | Request an on-device suggested action or Pre Help answer (when Apple Intelligence is on) |

**⌘N** adapts to what has focus:

| Focused area | What **⌘N** opens |
| --- | --- |
| File editor pane | New untitled file |
| Chat pane | New chat |
| Terminal pane | New terminal |
| Anywhere else | New window |

## A quick first workflow

1. Press **⇧⌘O** to open a workspace folder, then double-click a file in **Projects** to edit it.
2. Select a few lines and press **⌘K** to start a chat beside your file with that selection attached.
3. Press **⌘J** to toggle a terminal, or press **⌘L** and type a task name to run a build.
4. Click **Changes** in the sidebar to inspect diffs, stage hunks, and commit.
