# Settings and highlighting

Press ⌘, and search for a setting. Pick **Global** for your defaults or **Workspace** for this folder. Use **Open JSON** to edit the selected settings file. Workspace preferences live in `.pre/settings.json`.

Adjust editor font, tab width, line numbers, and wrapping under editor settings. Use **Keyboard Shortcuts** to customize commands. Shortcuts can depend on which view has focus.

## Customize syntax highlighting

Save a language definition in `.pre/languages/` for one workspace or in `~/Library/Application Support/Pre/Languages/` for all windows. For example, this definition highlights a keyword in files ending in `.recipe`.

```json
{"id":"recipe","name":"Recipe","extensions":["recipe"],"words":{"keyword":["mix"]}}
```

Save a theme in `~/Library/Application Support/Pre/Themes/` and choose it under **Settings → Syntax Highlighting → Theme**. Editing the selected theme updates open editors.
