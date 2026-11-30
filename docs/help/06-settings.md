# Settings and highlighting

Press ⌘, and search for a setting. Pick **Global** for your defaults or **Workspace** for this folder. Use **Open JSON** to edit the selected settings file. Workspace preferences live in `.pre/settings.json`.

If a settings file has a mistake, such as an unknown key or a wrong value, Pre ignores that entry and lists it in **Problems** and under **Settings › General › Settings Diagnostics**.

Under **Settings › General › Workspace**, configure whether `.pre/` stays out of Git, where Find in Files results open, and the **Plan Folder** (`plan.folder`) if you store the project plan in a committed repository folder such as `docs/plan` instead of local `.pre/plan/`. Use **Move Plan…** there (or in the **Plan** menu) to move an existing plan either way.

Adjust editor font, tab width, line numbers, and wrapping under editor settings. Use **Keyboard Shortcuts** to customize commands. Shortcuts can depend on which pane has focus.

## Sidebar

Under **Settings › Sidebar**, choose how many closed dynamic entries appear below the divider. The defaults are 8 recent files, 3 recent folders, 1 past terminal, 3 recent commits and 3 past chats. Entries currently open in a pane or popup always appear and don't count toward these limits. The newest commits, terminals and chats are shown, and the most recently used files and folders. The unified input box (⌘L) still finds the hidden ones, including the latest 20 commits.

Under **Opening from the Sidebar**, choose where each kind of entry opens when you choose it and it isn't already shown. Every kind has its own picker: files, folders, the main and reference folders, chats, plans, terminals, builds, Changes, diffs, commits, Worktrees, Find, Problems, Tasks, Home, Settings, Help and Recently Closed. The choice applies to sidebar clicks, the Go menu, sidebar matches in the unified input box, **New Chat**, **New Terminal** and running builds. Moving through the sidebar with the arrow keys, opening a file from Projects and opening a Find match keep their own behavior.

- **Last Used** (the default) follows the last pane or split you chose for that kind, else its usual place.
- **Full Area** puts the other panes away. Their sessions and edits stay available in the sidebar.
- **Split Left**, **Split Right**, **Split Top** and **Split Bottom** open beside the focused pane.
- **Popup** floats the entry above the panes.

An entry that's already in a pane is just focused. Open to the Right and the other directional commands, and dragging to a pane edge, always win.

## Customize syntax highlighting

Save a language definition in `.pre/languages/` for one workspace or in `~/Library/Application Support/Pre/Languages/` for all windows. For example, this definition highlights a keyword in files ending in `.recipe`.

```json
{"id":"recipe","name":"Recipe","extensions":["recipe"],"words":{"keyword":["mix"]}}
```

Save a theme in `~/Library/Application Support/Pre/Themes/` and choose it under **Settings → Syntax Highlighting → Theme**. Editing the selected theme updates open editors.
