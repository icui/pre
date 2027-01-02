# Unified input and suggestions

Press **⌘L** (**Go → Command Bar**)—or simply start typing when no editor or text field has focus—to open the unified input box in the title bar. Pick a result with the arrow keys and press **Return**, or press **Esc** to return to your work.

On iPad, tap the command bar in the title bar, then tap a result. With a keyboard, use **↑** and **↓** to move the highlight and **Return** to open the selected result.

A file, folder, or sidebar entry you pick follows the window's pane rule: it focuses an existing pane, fills a single pane or an empty/provisional split slot, or opens as a popup when every pane in a split layout is permanent. Press **⌥Return** (or **⌥-click** a result) to use the alternate placement (popup instead of pane, or pane instead of popup).

## Find files on iPad

The command bar searches the whole project, including folders you haven't opened. Type part of a name or path, such as `chats` or `Sources/Pre/ChatsUI.swift`; files with the same name show their folder. Items `.gitignore` excludes don't appear unless they're already in the sidebar, such as a file you opened recently. To open any other, type its exact path. Paths outside the project aren't available.

Touch and hold a result and choose **Open as Popup** or **Open in Pane** to use the alternate placement. With a keyboard, press **⌥Return** or **⌥-click**. Start with `/` to search only commands.

## Query prefixes and examples

| What you type | What it does |
| --- | --- |
| `WorkspaceWindow.swift` | Fuzzy-open a file or sidebar entry |
| `Sources/Pre/` | Open a subfolder as its own **Projects** entry (trailing `/`) |
| `Sources/Pre/ChatsUI.swift`, `/Users/me/notes.txt`, `~/notes.txt` | An exact path shows that file (or folder) first, at once, even outside the workspace |
| `/add reference` | Search commands available in the current window (unless it's an existing absolute path) |
| `:42:5` (or `42` with a file open) | Jump to line 42, column 5 in the active file |
| `find in files TODO` | Start a workspace-wide search for `TODO` |
| `$ git status` | Run a shell command in a new terminal |
| `help worktrees` | Jump straight to the matching Pre Help topic |
| `New Chat with Claude` | Start a chat with a specific agent or model |

## Search topics

Type `help` followed by any topic or keyword—such as `help gestures`, `help tasks`, or `help worktrees`—to open that article directly. Help matches topic titles, section headings, and article text. Inside **Help → Pre Help**, use **Filter help…** to narrow topics, and press **⌘Return** to expand the popup into a side-by-side pane.

## On-device suggestions

With Apple Intelligence enabled, you can also type a plain-English request (such as “run the tests” or “how do I revert an agent run?”) to get a suggested action or a short answer from Pre Help. It appears as you type; press **Tab** to request it right away, or whenever **Auto-Predict Intent While Typing** is off. See **On-device intelligence (AFM)** for details.
