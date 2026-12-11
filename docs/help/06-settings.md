# Settings and highlighting

Press **⌘,** and start typing—the filter field already has focus, so your text narrows settings right away. Switch between **Global** (your defaults) and **Workspace** (stored in `.pre/settings.json`), or click **Open JSON** to edit the underlying file directly.

## General, editor, and shortcuts

- **Workspace** (**Settings → General → Workspace**): configure whether `.pre/` stays out of Git, where **Find in Files** opens matches, and the **Plan Folder** (`plan.folder`) for committed plans (such as `docs/plan`). Use **Move Plan…** there or in the **Plan** menu to move an existing plan.
- **Title Bar** and **Pane Headers** (**Settings → General**): choose which title bar items and header controls show (`titlebar.hiddenItems`, `paneHeader.hiddenItems`). By default, the title bar shows Sidebar Toggle, Branch & Worktree, and on-demand Pull Request, Live Activity, and Problems indicators, while optional action and layout buttons (Run Task, New Chat, New Terminal, Layout Menu, Split Right, Split Below) are off. Right-clicking the title bar or a pane header changes the same settings.
- **Editor**: adjust font, tab width, line numbers, word wrap, and **Diff Layout** (**Split** or **Unified**, `editor.diffLayout`).
- **Keyboard Shortcuts**: rebind commands; shortcuts can be scoped to which pane has focus.
- **On-Device Intelligence** (**Settings → General**): turn the **On-Device Model** on or off, and choose whether it predicts intent while you type and auto-generates commit messages. **Pull Requests → Draft Pull Requests With** picks who drafts new pull requests (the on-device model or an agent CLI).
- **Diagnostics**: if a settings file contains an unknown key or invalid value, Pre ignores that entry and reports it in **Problems** and under **Settings → General → Settings Diagnostics**.

## Sidebar

Under **Settings → Sidebar**, **Dynamic Entry Order** sets how entries below the divider are ordered: **Groups by Recent Activity** (the default), **Entries by Recent Activity**, or **Custom Group Order** (move groups up or down yourself). You also choose how many closed dynamic entries appear. Entries currently open in a pane or popup, and files with unsaved changes, always appear and never count toward these limits. Entries with build errors or unreviewed agent changes fill the limited rows first.

| Entry type | Default visible closed entries |
| --- | --- |
| Recent files | 8 |
| Recent folders | 3 |
| Recent commits | 3 |
| Past chats | 3 |
| Past terminals | 1 |

The newest commits, terminals, and chats appear first, along with the most recently used files and folders. The unified input box (**⌘L**) still finds hidden items, including the latest 20 commits.

**Suggest One Extra Entry per Group** (on by default; needs the on-device model) lets AFM show one more entry in a limited group when it relates to your current work. Hover it to see why.

### Where entries open

Under **Settings → Sidebar → Where Entries Open**, choose whether each group opens in a **Pane** or as a **Popup** when it isn’t already visible. This applies to sidebar clicks, the Go menu, the unified input box, and menu commands and their shortcuts (such as **⇧⌘F** or **⌘,**).

| Group | Entries | Default |
| --- | --- | --- |
| **Files** | Files, folders, explorers | **Pane** |
| **Chats** | Chats and the project plan | **Pane** |
| **Terminal** | Terminals, task output, Tasks, Problems | **Pane** |
| **Source Control** | Changes, diffs, commits, Worktrees | **Pane** |
| **Utilities** | Find in Files, Settings, Help | **Popup** |
| **Navigation** | Home, History, Recently Closed | **Pane** |

- **Pane** fills a blank slot or replaces the least recently used pane without changing your split layout.
- **Popup** floats the entry above the panes.

An entry that is already open is simply focused. Dragging to a pane edge and **View → Layout** split commands explicitly add or remove splits.

## Customize syntax highlighting

Add custom language definitions or themes without rebuilding Pre:

| Customization | Workspace path | Global path |
| --- | --- | --- |
| Language definition | `.pre/languages/*.json` | `~/Library/Application Support/Pre/Languages/*.json` |
| Color theme | — | `~/Library/Application Support/Pre/Themes/*.json` |

For example, this definition highlights `mix` as a keyword in `.recipe` files:

```json
{"id":"recipe","name":"Recipe","extensions":["recipe"],"words":{"keyword":["mix"]}}
```

Choose a custom theme under **Settings → Editor → Appearance → Theme**. Editing the active theme file updates open editors immediately.
