# Settings and highlighting

Press ⌘, and start typing: the filter field has focus, so your text narrows the list right away. Pick **Global** for your defaults or **Workspace** for this folder. Use **Open JSON** to edit the selected settings file. Workspace preferences live in `.pre/settings.json`.

If a settings file has a mistake, such as an unknown key or a wrong value, Pre ignores that entry and lists it in **Problems** and under **Settings › General › Settings Diagnostics**.

Under **Settings › General › Workspace**, configure whether `.pre/` stays out of Git, where Find in Files results open, and the **Plan Folder** (`plan.folder`) if you store the project plan in a committed repository folder such as `docs/plan` instead of local `.pre/plan/`. Use **Move Plan…** there (or in the **Plan** menu) to move an existing plan either way.

Adjust editor font, tab width, line numbers, and wrapping under editor settings. Use **Keyboard Shortcuts** to customize commands. Shortcuts can depend on which pane has focus.

## Sidebar

Under **Settings › Sidebar**, choose how many closed dynamic entries appear below the divider. The defaults are 8 recent files, 3 recent folders, 1 past terminal, 3 recent commits and 3 past chats. Entries currently open in a pane or popup always appear and don't count toward these limits. The newest commits, terminals and chats are shown, and the most recently used files and folders. The unified input box (⌘L) still finds the hidden ones, including the latest 20 commits.

Under **Where Entries Open**, choose where each group of entries opens when it isn't already visible: **Files & Folders**, **Chats & Plans** (defaults to **Right Pane**), **Terminals & Builds** (defaults to **Bottom Pane**), **Git & Review**, and **Tools & App**. The choice applies to sidebar clicks, the Go menu, sidebar matches in the unified input box, **New Chat**, **New Terminal**, and running builds. Moving through the sidebar with the arrow keys, opening a file from Projects, and opening a Find match keep their own behavior.

- **Current Pane** replaces the focused pane.
- **Single Pane** closes other panes so this entry fills the window. Other entries stay available in the sidebar.
- **Left Pane**, **Right Pane**, **Top Pane**, and **Bottom Pane** reuse an existing pane on that side, or split the layout if none exists.
- **Popup** floats the entry above the panes.

An entry that's already in a pane is just focused. Open to the Right and the other directional commands, and dragging to a pane edge, always win. To choose where **Find in Files** opens matched files, see **General › Open Find Results In**.

## Customize syntax highlighting

Save a language definition in `.pre/languages/` for one workspace or in `~/Library/Application Support/Pre/Languages/` for all windows. For example, this definition highlights a keyword in files ending in `.recipe`.

```json
{"id":"recipe","name":"Recipe","extensions":["recipe"],"words":{"keyword":["mix"]}}
```

Save a theme in `~/Library/Application Support/Pre/Themes/` and choose it under **Settings → Syntax Highlighting → Theme**. Editing the selected theme updates open editors.
