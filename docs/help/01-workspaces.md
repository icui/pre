# Folders and panes

Each Pre window belongs to one **main workspace folder** and any number of **reference folders**. Git commands, `.pre/` settings, and workspace tasks always use the main folder; reference folders are browsed and edited alongside it.

Resize a workspace window to save its size on this Mac. Reopening the main folder restores that size, adjusted to fit the current display. A new workspace starts at the last workspace window size.

Use **View → Entry** to open the selected sidebar entry in a pane, a split or a popup, or to close it.

Choose **View → Enter Full Screen** to expand the workspace. The sidebar and main area extend behind the title bar. The unified input box and your selected controls stay above the panes. Hover over the upper-left corner to reveal the window buttons, even with the sidebar hidden. Click green to exit full screen, or press ⌃⌘F.

On Mac and iPad, the sidebar is translucent in a window and a solid color in full screen. Pre remembers whether you hid the sidebar in each project; a new project starts with your latest choice. On iPad, only a choice made in a window that is wider than it is tall is remembered.

## Open folders and files

### Browse a folder

A folder's explorer has two views. Choose one from the view menu in its header:

- **Tree** expands folders in place.
- **Columns** shows each folder you select in the next column.

On Mac, double-click a file to open it, or select it and press Space to preview it in a popup. On iPad, tap it.

Drag a file or folder from either view onto a pane to open it there, or onto a pane's edge to split it. From a popup, the popup hides while you drag so you can reach the panes. On iPad, touch and hold the row, then drag.

On iPad, touch and hold anywhere on a file or folder row in Explorer. The row shades in place as its menu opens. Slide to scroll before the menu opens to cancel.

| Goal | How |
| --- | --- |
| Open a workspace folder | **Workspace → Open Workspace Folder…** (`⇧⌘O`), drag a folder from Finder onto the Pre app icon, or run `pre <folder>` in a terminal |
| Open a file from Finder or a terminal | Drag it onto the Pre app icon, choose **Open With → Pre**, or run `pre <file>`; it opens in the window whose folder holds it, otherwise in the frontmost window |
| Open any file or folder in this window | **File → Open…** (`⌘O`), or drag items from Finder onto the window (a highlight shows the drop target) |
| Reopen a recent workspace folder | **File → Open Recent**, or right-click Pre's Dock icon and choose a folder |
| Add a reference folder | **Workspace → Add Reference Folder…** (`⌥⌘O`) |
| Open or manage files in **Projects** | Click to select (**⌘-click** / **⇧-click** to multi-select, **⌘A** to select all); double-click or press **⌘↓** to open, **⌘↑** for the enclosing folder, **Return** to rename, **Space** to preview as a popup, **⌘C** / **⌘V** / **⌥⌘V** to copy, paste, or move items (interoperable with Finder), **⌘⌫** to move to Trash, or right-click for more actions |
| Preview files in **Projects** | Shown automatically when a file is selected (press **⇧⌘P** to toggle the preview pane on or off) |

If a workspace folder is already open in another window, Pre brings that window forward. Opening the main folder, a reference folder, or a pinned item reopens its existing entry.

## Open from a terminal

Click **Add to PATH** in **Settings → Environment → Shell Command** once (macOS asks for an administrator password). Then:

```sh
pre .              # open the current folder as a workspace
pre src/main.swift # open a file
pre a.txt b.txt    # in each window, the first opens, the rest are added to the sidebar with a dot
```

Files go to the window whose folder holds them, including a folder named in the same command (`pre . README.md`); the window with the first file named ends up in front. `pre` with no paths brings Pre forward; `pre --help` lists the options. Click **Remove** in the same place to take it off the PATH.

## Open several items at once

Select several files or folders in **Projects** and double-click, press **⌘↓**, or click **Open All** in the preview pane (or drop several items from Finder onto the window). The first item in the list opens like any other entry (in an available pane slot, or as a popup when every pane in a split layout is permanent); the rest are added to the sidebar with a dot. You can also drag a multi-selection from **Projects** onto the main area or the sidebar: the first item opens where you drop it, and the rest are added to the sidebar with a dot. Items not opened yet don't count toward the sidebar's recent files and folders limits, so none are left out.

Press **⌥⌘U** (**Go → Next Unread**) to open the topmost item with a dot in the sidebar; opening an item clears its dot. Unread chats are included. Close an item from the sidebar to skip it.

To add items without leaving what you're working on, right-click them in **Projects** and choose **Open in Background** (or **Open N Items in Background**). Find in Files results and Changes rows have the same item (**Open File in Background** in Changes). The items appear in the sidebar with a dot, and the main area stays as it is. Items already open or pinned are left as they are.

## Open a folder as its own entry

To keep a subfolder at hand, open it as its own **Projects** entry:

- Drag the folder from **Projects** onto a pane edge (or the middle to replace it).
- Right-click the folder in **Projects** and choose **Open** or **Open as Popup**.
- Choose **File → Open Containing Folder** for the active file, or right-click a file in the sidebar, Find in Files, Changes, Problems, or **Projects** and choose **Open Folder** to open its containing folder with that file selected.
- Right-click any folder in the sidebar and choose **Open Enclosing Folder** to open its parent with that folder selected, or right-click the main folder for **Open .pre Folder**.
- **⌘-click** a file or folder pane title for a Finder-style list of enclosing folders; right-click the header for **Enclosing Folders**, **Copy Path**, **Copy Relative Path**, and pane controls.
- Press **⌘L** and type a folder path ending in `/`, such as `Sources/Pre/`.

Folder entries are dynamic, like files: the sidebar shows up to 3 closed recent folders (change this under **Settings → Sidebar → Visible Recent Folders**), plus any folder currently open. Pin a folder to keep it. In **Outline** mode, click a folder’s disclosure chevron (or double-click the row) to expand or collapse it.

| Sidebar indicator | Meaning |
| --- | --- |
| Grid icon | Main workspace folder |
| Folder with gear | Reference folder |
| Plain folder | Other folder entry |
| `name · ~/path` suffix | Item outside the main folder (hover for full path) |

Rename, Duplicate, and Move to Trash are disabled for the main folder and reference folders, even when one lives inside another.

## Arrange your workspace

The main area is divided into **panes**, each showing one sidebar entry. A **popup** floats an entry above the panes instead. Every entry lives in one place at a time: a pane, a popup, or only the sidebar.

| Action | How |
| --- | --- |
| Split or swap panes | Click **Split Right** (`⌘D`) or **Split Below** (`⇧⌘D`) in the title bar—splits the focused pane if one has focus, or the full window otherwise; drag a sidebar entry, pane header, or **Projects** item onto a pane edge to split, or drop in the middle to replace (dropping an already-open pane onto another occupied pane swaps them); or choose **View → Layout → Split Left / Right / Above / Below** (`⌥⇧⌘←/→/↑/↓`) |
| Pin in sidebar | Drag a pane title or **Projects** item into the pinned section, or drop in the lower section to put it first in the dynamic list |
| Sort, hide or show pinned entries | Right-click a pinned entry → **Edit Pinned Entries…** (see [Sidebar settings](06-settings.md#pinned-entries)) |
| Peek as a popup | Swipe right on a sidebar row, **⌥-click** a sidebar row, press **⌥⌘1–⌥⌘9** for pinned entries (or add **⌥** to pane shortcuts such as `⌥⌘J` Terminal, `⌥⌘Y` History, `⌥⇧⌘M` Problems, `⌥⇧⌘H` Home, `⌥⌘K` New Chat), or right-click → **Open as Popup** (`Esc` pops the top popup, click a peeking card behind it to jump back, **View → Layout → Expand Popup to Pane** or `⌘Return` expands it to a pane). Closing a stacked popup puts its entry back in the pane it came from |
| Minimize to sidebar | Click **−** in the pane header, or pinch in over the pane or popup |
| Close or hide | Swipe left on a sidebar row, or click **×** / press `⌘W` (`⌘Z` undoes a sidebar close/hide); click **×** or press `⌘W` again on an empty slot to remove it |
| Close split | **View → Layout → Close Split** (`⌥⇧⌘W`) or right-click the pane header to close the pane and remove its slot without leaving an empty pane |
| Back / forward in a pane | Two-finger swipe right (back) / left (forward) inside the body, or right-click a pane header → **Customize Header…** and turn on **Back and Forward** to show the **‹** / **›** buttons when the pane has history (press and hold for the list) |
| Reopen last closed pane | **File → Reopen Last Closed Pane** (`⇧⌘T`); press repeatedly for earlier panes |
| Close other panes | **File → Close Other Panes** (`⌥⌘W`) |
| Reset split sizes | **View → Layout → Reset Split Sizes** |

On iPad, touch and hold a pane or popup title to open its menu. Keep your finger down and drag to a pane edge to split, or to the center to move or swap panes.

Pre uses a **fixed layout**: your pane splits never change unless you drag to a pane edge or use an explicit layout command (**View → Layout → Split Left / Right / Above / Below**, **Reset Split Sizes**, **Close Split**, or **Close Other Panes**). In a single-pane window, opening a non-utility entry replaces the pane—step back with a two-finger swipe right (or **‹** in the header on iPad) if needed. In a split layout, opening an entry fills a blank slot or replaces a **provisional** pane (shown with an *italic* title, so browsing **Projects**, the sidebar, or **⌥⌘U** reuses one slot); once every pane is permanent, new entries open as a **popup** instead of replacing an occupied pane. Scrolling or single-clicking inside a provisional pane leaves it provisional; edit a file, type in a terminal or chat composer, double-click its header, or choose **Keep Pane** to make it permanent and turn its title upright. Closing or minimizing an occupied pane leaves its slot blank with a dashed border; from an empty slot you can restore the previous pane (closed or minimized), use its shortcut buttons (New File, New Chat and Terminal by default), open an active item—live chats, running or finished tasks, open terminals, and unsaved files not currently visible in another pane—directly in that slot (the **Active** section stays hidden when nothing is active), split or reset split sizes, or click **×** (or press **⌘W** a second time) to remove the slot.

To choose the empty pane's shortcut tiles, open its **⋯** menu (or right-click it) and pick **Customize Empty Pane…**. Use the switches to show or hide tiles, drag rows to reorder them, and set **Columns** (2 to 6). Changes apply at once; **Restore Defaults** undoes them all. Besides the defaults you can add New Claude Chat, New Codex Chat, New Antigravity Chat, Changes, Worktrees, Plan, Home, Find in Files and History. Tiles that need a folder or a Git repository stay hidden where they can't run. To pin a workspace folder as a tile in the empty pane, right-click it in **Projects**, the sidebar, or a folder pane header and choose **Pin to Empty Pane** (saved per workspace; right-click the tile or the folder again to unpin).

By default, **Utilities** (Find in Files, Settings, Help) always open as a **Popup** (turn off **Settings → General → Panes → Open Utilities as Popups** to let them use available pane slots like other entries).

Reopening a utility already in the popup stack brings its card to the front.

Links and rows inside a view—Find matches, History, Changes, Problems, and file links in chats and terminals—open in another blank or provisional pane in a split layout, or as a popup when no other slot is available (including in a single-pane window). If the item is already in another pane, Pre goes there instead. In lists, **⌥-click** opens a permanent pane and **⌘-click** opens a split to the right. In Changes, Branch Changes, and History, the context menu also offers **Open to the Right**.

**× (Close / ⌘W)** ends what the pane shows—a terminal exits, an active chat finishes, a running task stops and clears its output, and utilities (Projects, Changes, Find, Settings, Help) start fresh next time. Unsaved files and running work ask first. On iPad, closing a pane keeps a file’s unsaved edits and a utility’s state. **− (Minimize)** puts the pane away without stopping or resetting anything. Closing a popup only dismisses it.

In a file, chat, or terminal popup, **⌘N** replaces the top popup with a new entry of the same type. The panes underneath stay in place. Use **Expand Popup to Pane** (⌘Return) to move the popup into a pane. If the replaced popup came from a pane, the new entry expands into that pane.

When a file, chat, or terminal pane has focus, **⌘N** opens a new pane of that same type (New File, New Chat, or New Terminal); elsewhere, **⌘N** opens a new window. To bring back built-in pinned entries you hid or unpinned, use [**Settings → Workspace → Sidebar → Pinned Entries**](06-settings.md#pinned-entries). An entry you pinned yourself has **Unpin** instead of **Hide**; once unpinned, it can be closed as usual.

When you quit (**⌘Q**), Pre asks about unsaved files and running terminal commands, tasks or chat background work, then stops chat agents and background commands within a few seconds.

## Choose title bar and header buttons

Right-click the title bar and choose **Customize Toolbar…** (on iPad, **⋯ → Customize Toolbar…**). Use the switches to show or hide items, and drag rows to reorder them or move them before or after the input box. Changes apply at once; **Restore Defaults** undoes them all.

By default, Pre shows **Sidebar Toggle**, **Branch & Worktree** and **Changes** (in Git workspaces; **Changes** shows a count when files have changed), **Execution Host** (the [button for where work runs](04-terminal-and-tasks.md#choose-where-work-runs)), and three on-demand status items that appear only when relevant: **Pull Request & Checks**, **Live Activity** (running or attention-needing chats and builds, and chats with background work), and **Problems**. Click or tap **Live Activity** to open the running chat or task; with several, or when it’s already in front, it shows a list. Optional action buttons (**Run Task**, **New Chat**, **New Terminal**, **Layout Menu**, **Split Right**, **Split Below**, and **New Popup**) are off by default.

On iPad, the branch button is at the top of the sidebar while the sidebar is showing. When you hide the sidebar, it moves to the toolbar.

To open an empty pane over your layout, turn on **New Popup** in **Customize Toolbar…**. Click or tap it, then choose a shortcut, pinned folder, or **Active** item. It opens in the same popup. If it’s already open, Pre brings it forward. Use **Customize Empty Pane…** in the popup’s header to change the tiles it shares with empty panes. Close the popup with **×** or **Esc**.

Right-click a pane or popup header (touch and hold it on iPad) and choose **Customize Header…** to do the same for the controls that kind of pane can show, such as the file view modes or an explorer's **New File**. Your choices apply to every pane with the same controls. **Back and Forward**, **Minimize to Sidebar** and **Expand to Pane** can be hidden but not moved. **Close** always shows, and hidden actions stay available from the menus and their shortcuts.

The iPad has the same items as the Mac, except **Pull Request & Checks** and **Sidebar Toggle** (the system's sidebar button always shows). When space is tight, names shrink to icons first. Then the least urgent items leave the toolbar, whatever their order, starting with the popup, split and layout buttons. Their actions stay in **⋯**.

## Browse history

The sidebar shows only the newest past chats and closed terminals. Press **⌘Y** (**Go → History** on Mac, or **⋯ → History** on iPad) to open the full list in a pane.

1. Choose **Chats** or **Terminals** at the top.
2. Type in the filter field to narrow results—every word must match (title, provider, terminal host or folder, command, or output).
3. Click or tap a row to open it as a popup, or open its context menu and choose **Open in Pane** or **Open to the Right**.
4. To delete a past chat or closed terminal for good, open its context menu and choose **Delete…**. Closing one in the sidebar only hides it there.

You can also open the context menu on any past chat or closed terminal in the sidebar and choose **Show All in History**. For commit history, open **Changes** (or right-click / touch and hold a commit in the sidebar and choose **Show Commit History in Changes**).

## Projects on iPad

Choose a project in **Home** or press **⌘L** and search for it. An empty window opens the project in place. If the window already has a project, Pre opens a new window or brings the project’s existing window forward. Creating a project, opening a folder from Files and cloning a repository follow the same rule.

Each window has its own panes, editors and running work. The project list, settings and hosts are shared.

On iPad, **Home** lists your projects in two groups—matching the Mac sidebar and Home pane:

- **On This iPad**: folders in Pre's own folder (**On My iPad › Pre** in Files). Tap **New Project…** to create one, or **Clone Repository…** to clone a Git repository (see [Remotes on iPad](05-git.md#remotes-on-ipad)). Folders you add, rename or delete there in Files show up in Pre the next time you switch back to it.
- **From Files**: any folder you pick with **Open Folder from Files…**, such as iCloud Drive or another provider. Pre remembers it, so it reopens after a relaunch without picking it again. Close its window first if the folder is open, then touch and hold it in Home to choose the folder again or remove it from the list. Removing it leaves its files alone.

With no project open, **Home** is pinned in the sidebar and open in the main area. Tap a project to open it. The sidebar then lists its entries, as on the Mac: the project's folder, **Changes**, **Plan**, **Chat**, **Terminal** and your workspace tasks above the divider, and recent files, folders, commits, past chats and closed terminals below it. Viewing a diff, such as a file an agent changed, doesn’t add it to recent files. **Configure Task** appears while the project has no tasks; tap it to create and open `.pre/tasks.json`. Choose the order below the divider and how many closed entries show under [**Settings → Sidebar**](06-settings.md#sidebar). To open another project or reach **Home** from a project window, choose **⋯ › New Window** (**⌘N**) or search for the project in the command palette (**⌘L**). A file with unsaved edits shows a dot.

Swipe left on a sidebar entry to **Pin** or **Unpin** it, **Save** or **Discard** an edited file, or **Close** or **Hide** the entry. Closing an edited file from its menu asks whether to save it first. An entry you pinned yourself has **Unpin** instead of **Close** or **Hide**, and stays when you save or discard its edits. With a keyboard, **⌘Z** brings back the last entry you closed or hid. A hidden entry also returns when you open it, or turn it on under [**Settings → Workspace → Sidebar → Pinned Entries**](06-settings.md#pinned-entries), where you can also sort pinned entries.

Tap **▶** on a workspace task to run it and **■** to stop it. Tap a file's Git status letter to see its changes. Files added with **Open in Background** show a dot until you open them; **⌥⌘U** opens the next one. Touch and hold a sidebar entry to show its menu. Lift your finger to choose an action, or keep holding and drag the entry to a pane edge to split it. A small label with the entry’s icon and name follows your finger. To open a popup with a right swipe, start moving without pausing.

Tap the centered project title in the toolbar or press **⌘L** to open the floating command palette and search recent entries, projects, every file and folder in the project, and available commands. Use ↑ and ↓ to select a match and Return to open it; press Escape or tap outside to dismiss it. See [Unified input](03-unified-input.md#find-files-on-ipad) for paths and opening in a popup or pane. The **⋯** workspace menu opens **New Window** (**⌘N**), **Hosts…**, **History** (**⌘Y**), **Settings** (**⌘,**) and **Pre Help** (and **Home** in an empty window). Beside it, the [location button](04-terminal-and-tasks.md#choose-a-host-on-ipad) shows where the project’s tasks, terminals and new chats run. Choose what the toolbar shows with [**⋯ → Customize Toolbar**](#choose-title-bar-and-header-buttons). In Settings, choose whether utilities and command bar entries open as popups. These choices apply across projects on this iPad.

Entries open where they would on the Mac by default. A file or folder opens in a pane, and **Pre Help** opens as a popup over the panes. Tap **Expand to Pane** to dock it, or tap outside it to dismiss it.

If the item is already open in a pane, the popup grows from that pane. Otherwise, it grows from the sidebar row you tapped or opens in place when you use the command palette or the **⋯** menu. When you dismiss it, it shrinks back to its sidebar row. If the row is out of view or another popup is underneath, the popup closes in place.

In a folder's explorer, tap a file to open it in that pane's layout. From a popup, it opens as another popup in front. Touch and hold an explorer row to choose **Open in Pane** or any of the four split directions.

Swipe right on a sidebar entry to open it as a popup (an entry open in a pane floats out of it), or touch and hold an entry and choose **Open as Popup**. When popups stack, tap a recessed card peeking behind the active popup to jump back to it. Swipe left on a pane header to float it. On a popup header, swipe right to expand or left to dismiss. On a trackpad, swipe the header with two fingers. Tap **−** in a pane’s header or pinch in with two fingers on the screen or trackpad. The pane or popup shrinks more slowly as it approaches 80% of its size. Let go to minimize it. Spread back out before letting go to cancel. The card fades into its sidebar row. Tap the row to open it again, even before it gets there.

Drag a sidebar entry, pane header, or popup header over a pane—an accent highlight previews the center (replace/swap) or edge (split) drop zone before you let go.

For Markdown, HTML, SVG and CSV/TSV files, switch between **File** and **Preview** in the header or press **⇧⌘P**. Preview includes unsaved edits. Images, PDFs and other documents open straight in a preview (see [File previews](02-editing.md#file-previews)). Pinching a preview zooms it; once it’s zoomed all the way out, pinch in to minimize its pane. Quick Look previews keep every pinch, so tap **−** to minimize those. Press Escape to dismiss a popup.

A `.diff` or `.patch` file previews as a diff, in the same Split or Unified layout as on the Mac (see [Git and worktrees](05-git.md#diff-layout-split-and-unified)). To select code, touch and hold a word and drag, or drag with a pointer. Double-tap a word, triple-tap a line, or start in the line numbers to select whole lines. Shift-click extends the selection. The menu that appears offers **Copy**, plus **Copy New Code**, **Copy Old Code** and **Copy as Diff** in Unified, and **Select All**. Tap selected code to reopen the copy menu. VoiceOver reads each line with its change type and line number. With a keyboard, **⌘C** copies, **⌘A** selects all, and Escape clears.

An italic pane title marks a provisional entry. Switching files clears the previous selection. Edit the new file or double-tap its title to keep it. Tap **Save** in an edited file’s header to write it to disk.

Each pane's header has **‹ ›** once the pane has history to go back or forward to (touch and hold for the list; with a trackpad, swipe right or left with two fingers inside the pane), **−** to minimize it, and **×** to close it. A folder's header adds the view menu, **New File** and **New Folder**; a task's adds **Run**, **Stop** or **Rerun**, **Show Problems**, and **Edit tasks.json**. Touch and hold the header and choose **Customize Header…** to show, hide or reorder its controls. In a narrow pane, tap **⋯** for the header actions. Tap a pane to focus it; with a hardware keyboard, the Mac shortcuts work (**⌘D** Split Right, **⇧⌘D** Split Below, **⌘W** Close Pane, **⌘Return** Expand Popup, **⌘S** Save). With a mouse or trackpad, hover over the gap between panes to see the resize arrows. Drag the gap to resize the panes, or double-tap it to make them even. An empty pane shows a top bar to restore the last closed or minimized entry and adjust the split layout, plus shortcut tiles and an **Active** list of live chats, tasks, terminals and unsaved files not currently open in another pane (hidden when empty).

To show, hide or reorder the empty pane's tiles and set how many columns they use, tap its **⋯** (or touch and hold the pane) and pick **Customize Empty Pane…**. Drag a row by its handle to move it. The choices are the same as on the Mac except Worktrees and Home, and are saved on this iPad. **Plan** opens the plan in a pane, and **History** opens **History** (past chats and closed terminals). To add a folder as a tile, touch and hold it in the sidebar, an explorer or its pane header and choose **Pin to Empty Pane**. Pinned folders are saved with the project, so the Mac shows them too. Touch and hold the tile to unpin it.

The iPad remembers each project's panes and recent entries for itself, separately from the Mac and outside the project folder, and restores them when you reopen the project. Unsaved edits stay in their window when you switch files or windows. If you close a window with unsaved file edits, choose **Cancel** to go back and save or **Discard Changes** to close it and discard unsaved file edits in every workspace in that window. Press **⌘S** to save the focused file.

With a hardware keyboard, **⌥⌘N** (or **⌘N** in a file) creates a file and **⇧⌘N** a folder, in the focused folder or beside the focused file. **⇧⌘O** opens a folder, **⌥⌘W** closes the other panes and **⇧⌘M** shows Problems.

Pre won't overwrite something it didn't read:

- If a file changed elsewhere since you opened it, saving asks whether to replace it with your version or discard your changes and reload.
- A file that isn't downloaded shows **Download** and **Try Again** instead of opening.
- A file you can't write opens as **Read Only**.
- If Pre can no longer reach a Files folder (access was removed or the folder moved), the project stays in the list. Choose **Choose Folder Again…** to reconnect it.

Use **New File** or **New Folder** in a folder's header (or touch and hold empty space in the folder) to add a file or folder. In **Columns**, the header buttons add it to the last column's folder. To start a Git repository, touch and hold empty space in the project folder and choose **Initialize Git Repository**. Touch and hold (or secondary-click) sidebar entries, pane and popup headers, empty panes, explorer rows, and Find in Files results for the same context menus as the Mac—including **Open as Popup**, **Open in Pane**, **Open in Split**, **Open in Background**, **Peek Changes**, **View File History**, **Preview as Popup**, **Enclosing Folders**, **Copy Path** / **Copy Relative Path**, **Open Folder**, **Open .pre Folder**, **Rename…**, **Duplicate**, **Move to Trash**, and pane controls—omitting only Mac-only items such as Reveal in Finder. Save edits before moving an item to Trash. If the provider doesn’t support Trash, Pre won’t delete the item permanently.

Switch back to Pre or pull down in a folder to refresh open files and expanded folders. Saved files reload automatically. If you edited a file that changed elsewhere, keep your draft, replace the disk copy or reload it.

## Find in Files on Mac and iPad

Press **⇧⌘F** or choose **Find in Files** from the iPad workspace menu. Search includes unsaved edits. Use the buttons beside the search field for case, whole words, regular expressions and symbols, and the filter button for file type, include and exclude patterns, **Changed Files Only** (in a Git repository) and **Respect .gitignore**. Matches are grouped by file; choose a file name to collapse or expand its matches, and a match to open its location.

On iPad, the header has **Previous Match**, **Next Match** and **Refresh Search**. In a narrow pane they are in the header's menu. Touch and hold a file or match for more ways to open it. With a hardware keyboard, use **↑** and **↓** in the search field to choose a match and **Return** to open it. Closing Find's pane clears the search; minimizing it keeps the search.

Editing a match keeps your place in the list. Save to refresh the results. Search also refreshes after external changes on Mac and when you return to Pre on iPad. Unavailable files are counted separately. Download missing content in Files and refresh to search it.

## Install a local build

Run `scripts/install.sh` to build and install Pre locally. It quits Pre, replaces `~/Applications/Pre.app`, and opens it, moving the release app out of `build/`.

Run `scripts/install-sim.sh` to build `build/PreiPad.app`, install it on the iPad Simulator, and launch it.
