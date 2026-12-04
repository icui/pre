# Editing files

Click any file in **Projects** or the sidebar to open it in an editor pane. Recognized languages are syntax-highlighted automatically, with spelling and smart substitutions turned off for code.

## Essential shortcuts

| Action | Shortcut |
| --- | --- |
| Save active file / Save all | `⌘S` / `⌥⌘S` |
| Toggle line comment | `⌘/` |
| Indent / Outdent selection | `⌘]` / `⌘[` |
| Toggle word wrap | `⌃⌘W` |
| Jump to line (and column) | `⌘L` then `:42` or `:42:5` |
| Previous / Next cursor position | `⌃⌘←` / `⌃⌘→` (**Go** menu) |
| Find / Find and replace in file | `⌘F` / `⌥⌘F` |
| Next / Previous match | `⌘G` / `⇧⌘G` |
| Search across files | `⇧⌘F` |

## Disk changes and conflicts

When a file changes on disk while you have no unsaved edits, Pre reloads it automatically (press **⌘Z** to undo back to the previous contents). If you have unsaved edits, a banner lets you choose **Keep Mine** to keep your buffer or **Use Disk Version** to load the external changes.

## Context menu and chat handoff

Right-click in the editor for **New Chat with Selection** (or **New Chat with File**), **Add to Chat**, **Cut**, **Copy**, and **Paste**. Standard system items such as Font, Spelling, Writing Tools, and AutoFill stay in the menu bar to keep the editor menu focused.

## Find and replace

Press **⌘F** to search within the active file or **⌥⌘F** to replace text. Use **⌘G** and **⇧⌘G** to step through matches.

Press **⇧⌘F** to open **Find in Files** and search across the workspace:

1. Enter a query (literal text or regex) and optionally narrow it with include or exclude globs—for example, include `Sources/**/*.swift` and exclude `Tests/**`.
2. Click any result to jump straight to that file and line, or right-click a result for **Open as Popup** or **Add to Chat**.
3. To compare a tracked file with its last committed version, choose **File → Compare with Last Commit**.
