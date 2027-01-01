# Editing files

Double-click any file in **Projects** or click it in the sidebar to open it in an editor pane. Recognized languages are syntax-highlighted automatically, with spelling and smart substitutions turned off for code.

Line numbers appear beside the text, with the cursor's line emphasized. A wrapped line has one number. Hide them with **Settings → Editor → Line Numbers**.

On iPad, files have the same colors and line numbers as on the Mac, including read-only files, files on a host and the conflict editor. Long lines always wrap, and the text follows the iPad's text size. Themes and custom languages are Mac only.

Choose **File → New File** in a file popup to start a blank document in the same popup.

## Essential shortcuts

| Action | Shortcut |
| --- | --- |
| Save active file / Save all | `⌘S` / `⌥⌘S` |
| Toggle line comment | `⌘/` |
| Indent / Outdent selection | `⌘]` / `⌘[` |
| Toggle word wrap | `⌃⌘W` |
| Toggle file or explorer preview | `⇧⌘P` |
| Jump to line (and column) | `⌘L` then `:42` or `:42:5` |
| Previous / Next cursor position | `⌃⌘←` / `⌃⌘→` (**Go** menu) |
| Find / Find and replace in file | `⌘F` / `⌥⌘F` |
| Next / Previous match | `⌘G` / `⇧⌘G` |
| Search across files | `⇧⌘F` |

## File previews

Pre previews both text-based documents and binary files:

- **Markdown, HTML, SVG, and CSV/TSV** open in the editor with a **Preview** toggle in the pane header bar (or press **⇧⌘P**). Previews update live as you edit, and clicking relative links in Markdown opens those files in Pre.
- **Images and PDFs** open directly in a native preview pane with zoom, transparency grid (for images and SVGs), page count, and an **Open in Default App** link.
- **Other formats (including third-party software files)** open through macOS **Quick Look**, so any format supported by an installed Quick Look extension previews inside a pane or popup.

On iPad, the same formats preview the same way. Quick Look there uses preview extensions from your installed iPad apps. Pinch to zoom, double-tap an image to switch between Fit and a closer view, and use the share button to open a file in another app.

### Zoom

Zoom image, PDF, SVG, Markdown, and HTML previews with **View → Zoom In** (`⌘+`), **Zoom Out** (`⌘-`), and **Reset Zoom** (`⌘0`), or the magnifier buttons in the preview's status bar. Images and PDFs open fitted to the pane, and zooming starts from that fitted size. Reset Zoom returns to how the preview opened: Fit for images and PDFs, 100% for the others. Click the zoom level in the status bar to switch an image or PDF between Fit and 100%. Markdown text reflows as it grows, and each file keeps its zoom until you close the window.

In **Projects** (or any folder pane), a live preview column appears automatically when you select a file (press **⇧⌘P** to hide or show it). Press **Space** on a selected item—or right-click a previewable text file and choose **Preview as Popup**—to peek at it without leaving the folder.

## Disk changes and conflicts

When a file changes on disk while you have no unsaved edits, Pre reloads it automatically (press **⌘Z** to undo back to the previous contents). If you have unsaved edits, a banner lets you choose **Keep Mine** to keep your buffer or **Use Disk Version** to load the external changes.

Saving a file you opened through a symbolic link writes the file the link points to, and the link stays a link.

## Unsaved changes after a crash

While a file has unsaved edits, Pre keeps a copy of them on this Mac. If Pre quits unexpectedly, reopening the folder brings those files back as unsaved, including untitled ones, with a **Restored unsaved changes** banner. Save to keep them, or click **Discard Changes** to go back to the file on disk. If the file changed on disk in the meantime, the conflict banner appears instead, so you can choose **Keep Mine** or **Use Disk Version**.

Choosing **Don't Save** when you close a window or quit throws the copy away.

## Pasting formatted text into Markdown

In a Markdown file, **⌘V** turns formatted text copied from a web page, Google Docs, Pages, TextEdit or Notes into Markdown. Headings, bold, italic, code, links, lists, quotes, rules and simple tables are kept, and colors and fonts are dropped. Web images become `![alt](url)` links; embedded images are left out (paste images into a chat instead). **⌘Z** undoes the whole paste.

```
Read the [full docs](https://example.com/docs) or run `swift build`.

- First
- Second
```

Select some text and paste a web address over it to make a link: `[selected text](https://example.com)`. With nothing selected, the address pastes as it is.

Choose **Edit › Paste and Match Style** (**⌥⇧⌘V**) to paste plain text instead. Text copied from a code editor and files in other languages always paste as plain text.

Copying from the Markdown preview works the other way: pasted into Pages, Mail or Notes, the text keeps its links, bold, italic and code, without Pre's colors.

## Context menu and chat handoff

Right-click in the editor for **New Chat with Selection** (or **New Chat with File**), **Add to Chat**, **Cut**, **Copy**, and **Paste**. Standard system items such as Font, Spelling, Writing Tools, and AutoFill stay in the menu bar to keep the editor menu focused.

## Find and replace

Press **⌘F** to search within the active pane — code files, file diffs, chat review diffs, branch diffs, comparisons, past commits, live and past terminals, task output, chats, Pre Help, and Markdown or PDF previews — or **⌥⌘F** in a code file to replace text. Use **⌘G** and **⇧⌘G** to step through matches, **⌘E** to search for the current selection, and **Esc** to close the find bar.

On iPad, the same find bar works in the same kinds of panes, with the same keys on a hardware keyboard. Without one, touch and hold the pane's title and choose **Find in Page…**, or open the command palette and choose **Find in Page** or **Find and Replace**. In a narrow pane, the case, whole word and regex options move into one menu in the find bar. In a very narrow pane, on the Mac too, the controls move below the search field.

Press **⇧⌘F** to open **Find in Files** and search across the workspace. If you have text selected on one line of a file, it searches for that text.

1. Enter a query (literal text or regex) and use **Aa** (case), **ab** (whole word), **.*** (regex), or **ƒ** (symbol declarations only).
2. Open the filter bar to narrow results by **Scope** (**All Files**, **Code**, **Tests**, **Docs**), include/exclude globs (such as `Sources/**/*.swift` or `Tests/**`), and **Respect .gitignore**. In a Git repository, turn on **Changed Files Only** to search only files with uncommitted changes, including new files. It searches each file in full, not just the changed lines.
3. Click any result to open that file and line as a popup, **⌥-click** to open it in a pane, or **⌘-click** to open it in a split to the right. If Find is in a pane and the file is already in another pane, a click goes to that pane. Right-click a result for more, such as **Add to Chat**.
4. If a plain (non-regex) search finds nothing and a word of five or more letters looks like a misspelled name from your workspace, **No Results** offers **Search for “…”** with the corrected spelling, but only when that spelling has matches with your current options and filters. For example, `TaskDefinitoin` offers `TaskDefinition`. Click it to search again. This works without the on-device model.
5. To compare a tracked file with its last committed version, choose **Git → Compare with Last Commit**.
