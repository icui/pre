# Folders and panes

Choose **File → Open Workspace Folder…** (⇧⌘O) to open a workspace, or drag a folder from Finder onto the Pre app icon. If that workspace is already open, Pre brings its window forward. In **Projects**, click a file once to open it. Use the file’s context menu to rename, duplicate, reveal it in Finder, or move it to the Trash.

Press ⌘O or choose **File → Open…** to open a file or folder from anywhere on disk in the current window. You can also drag one or more files or folders from Finder or another app onto the window. A highlighted outline around the window shows where releasing will open the items. Files open in the editor and folders open in Projects. The item joins the dynamic sidebar entries. Choosing the main folder, a reference folder, or a pinned item reopens its existing entry. You can also find **Open…** with ⌘L.

Choose **File → Add Reference Folder** to browse and edit another folder in the same window. Git commands and workspace tasks use the main folder.

## Open a folder as its own entry

To keep a subfolder at hand, open it as a folder entry. It shows its own **Projects** list, like a reference folder:

- Drag the folder from **Projects** onto an edge of a pane (or the middle to replace it).
- Right-click the folder in **Projects** and choose **Open** or **Open as Popup**.
- Right-click a file in the sidebar, Find in Files, Changes, Problems, or a subfolder of **Projects** (or choose **File → Open Folder** / search **Open Folder** in ⌘L) to open its containing folder in **Projects** with the file selected. Right-click any folder in the sidebar (including the main folder and reference folders) and choose **Open Enclosing Folder** (or **File → Open Enclosing Folder** when a folder entry has no item selected) to open its parent folder with that folder selected. Right-click the main folder in the sidebar to choose **Open .pre Folder**.
- Right-click a file or folder pane or popup header for **Enclosing Folders**, path copying (**Copy Path** / **Copy Relative Path**), file or folder actions, and pane controls. ⌘-click the pane title for a Finder-style list of enclosing folders; choosing an ancestor opens it with the child on that path selected. In List and Icons, the child stays highlighted in the ancestor folder. Rename, Duplicate, and Move to Trash are unavailable for the main folder and reference folders, even when one is inside another.
- Press ⌘L and type the folder's path. Folder results end in `/`, like `Sources/Pre/`.

Folder entries are dynamic, like files. The sidebar shows up to 3 closed recent folders, plus any folder currently open in a pane or popup (open entries always show and do not count toward visible-entry limits). Change this with **Visible Recent Folders** (`sidebar.visibleRecentFolders`) in Settings. Pin a folder to keep it. In **Outline** mode, click a folder's row to expand or collapse it.

In the sidebar, the main folder shows a grid icon, reference folders a folder with a gear, and other folders a plain folder. Recognized file types and chat providers show distinct monochrome icons across the sidebar, Projects, pane headers, History, and Find in Files. Anything outside the main folder, including reference folders and their files, shows where it lives after its name, like `blender · ~/Documents` or `tasks.json · ~/Library/Application Support/Pre`. Hover to see the full path.

## Browse history

The sidebar shows only the newest past chats, commits and closed terminals. To see all of them, choose **Go → History** (⌘Y). History opens as a popup, which you can expand into a pane or pin like any other entry.

Pick **Chats**, **Commits** or **Terminals** at the top, and type in the filter field to narrow the list. Every word you type must match, for example a title, an author, a commit hash, or a terminal's folder or output. History loads the latest 200 commits. Click **Load More Commits** at the end of the list for older ones.

Click a row to open it. From a History popup, the item opens in the main area where its kind is set to open. From a History pane, it opens as a popup so the list stays in view. Right-click a row for **Open**, **Open as Popup** and, for a commit, **Copy Commit Hash**.

To clear the filter and jump straight to a list, right-click a past chat, commit or closed terminal in the sidebar and choose **Show All in History**.

## Arrange your workspace

The main area to the right of the sidebar is divided into **panes**. Each pane shows one sidebar entry, such as a file, a chat or a terminal. A **popup** shows an entry floating above the panes instead. An entry is in one place at a time: a pane, a popup, or only the sidebar.

Click a sidebar entry to open it. To keep two files visible, drag the entry onto an edge of a pane. Drag entries to reorder them, and use the pin button on a row to pin it. The sidebar's right-click menu keeps only actions without a quicker gesture, such as **Open as Popup**, file operations, chat actions, and **Close** or **Hide**. You can also drag a file or folder from **Projects** the same way; it joins the sidebar as it opens. Drop in the middle of a pane to show it there instead. Pin an entry to keep it handy.

To customize where each group of entries opens (current pane, single pane, a side pane, or a popup), see **Settings › Sidebar › Where Entries Open**. By default, **Chats & Plans** open in the **Right Pane**, **Terminals & Builds** open in the **Bottom Pane**, and everything else replaces the **Current Pane**. Side placements reuse an existing pane on that side instead of subdividing. Dragging an entry to a pane edge or using a directional open command always splits there.

Drag a file or folder from Projects or by its pane title into the sidebar. In the pinned section, release at the insertion line to pin it there. Drop anywhere in the lower section, including empty space, to put it first in the dynamic list. Dropping a pinned folder here also unpins it. Later activity can move it down again.

For a quick look, swipe right on a sidebar entry or choose **Open as Popup**. From the **Projects** context menu, the popup opens right next to the row you right-clicked, on whichever side has more room. From Find or Changes, it opens beside the list so the results stay visible. Press Esc to dismiss the popup or ⌘Return to expand it. Swipe left to close or hide an entry.

To put a pane or popup away, pinch in anywhere over it to minimize it into its sidebar row. To open a sidebar entry in a larger popup, spread your fingers on its sidebar row. While a popup is open, spread anywhere in the window to enlarge it to that larger size.

Choose **File → Reopen Last Closed Pane** (⇧⌘T) to reopen a pane closed in this window. Press it again to reopen earlier panes. Pre splits beside the former neighbor if it is still open, or to the right of the focused pane. A closed terminal reopens its saved transcript when terminal history is enabled.

When a chat, terminal, or file pane has focus, pressing ⌘N opens a new pane of the same type (New Chat, New Terminal, or a blank unsaved New File). Elsewhere, ⌘N opens a new window. Saving an untitled file asks where to save it.

A pane's × button (or ⌘W) closes what it shows, not just the pane. A terminal ends, an active chat finishes, and a task stops and clears its output. A folder, Changes, Find, Settings or the User Guide starts fresh the next time you open it. Unsaved files and task edits ask first, as do a running command, reply or task. **File → Close Other Panes** (⌥⌘W) closes every pane except the focused one, the same way, asking about each one that needs it. To put a pane away without changing anything, click − (Minimize to Sidebar). Closing a popup only dismisses it. Use ⌘Z to undo that action. Running work asks first: a busy terminal shows **Terminate** and a running chat shows **Stop**. Pinned entries, including **Terminal** and **Chat** before you start one, show **Hide**.

To bring back the built-in pinned entries you hid or unpinned, choose **Go → Restore Default Entries**. They return in their default order. Entries you pinned yourself stay pinned and keep any hide.

When you quit (⌘Q), Pre asks about unsaved files and running terminal commands or tasks. It then stops chat agents and background commands and quits within a few seconds without asking again.

## Install a local build

Run `scripts/install.sh` yourself to build and install Pre. It quits Pre, replaces `~/Applications/Pre.app`, and opens it. Installation moves the release app out of `build/`, leaving one release app bundle.

Swipe right with two fingers inside a pane to go back in its history, or left to go forward. An arrow shows the direction before you lift your fingers. Wide content scrolls first. Once you reach its edge, start a fresh swipe to navigate.
