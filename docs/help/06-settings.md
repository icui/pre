# Settings and highlighting

Press **⌘,** and start typing—the filter field already has focus, so your text narrows settings right away. Switch between **Global** (your defaults) and **Workspace** (stored in `.pre/settings.json`), or click **Open JSON** to edit the underlying file directly.

While you filter, each category shows how many settings match. In a narrow pane the categories move into a row above the settings.

To find a setting in your own words, press **⌘L**, type something like “make font size 15”, press **Tab** and choose **Open Setting**. Pre opens Settings with that row highlighted; you change the value yourself.

## General, editor, and shortcuts

- **Workspace** (**Settings → General → Workspace**): configure whether `.pre/` stays out of Git, the **Default Branch** (`workspace.defaultBranch`) to compare against in **Branch Changes** and target for new pull requests, and the **Plan Folder** (`plan.folder`) for committed plans (such as `docs/plan`). Use **Move Plan…** there or in **Workspace → Plan** to move an existing plan.
- **Where entries open** (**Settings → General → Panes**): Find in Files, Settings, and Help always open as popups by default (turn off **Open Utilities as Popups** to treat them like other entries). Each [workspace](05-git.md#workspaces) remembers its open panes and splits. Everything else replaces the pane in a single-pane window, fills an empty or provisional (*italic*) slot in a split layout, and opens as a popup once every pane is permanent. An entry that is already open is simply focused; dragging to a pane edge, expanding a popup, and **View → Layout** split commands explicitly place permanent panes or splits.
- **Title bar, pane header, and empty pane buttons**: right-click the title bar and choose **Customize Toolbar…**, or a pane header and choose **Customize Header…**, to show, hide and reorder buttons (**Back and Forward** pane header buttons are hidden by default on the Mac and shown on iPad). On iPad, use **⋯ → Customize Toolbar…** for the toolbar. Right-click an empty pane (touch and hold it on iPad) and choose **Customize Empty Pane…** for its shortcuts.
- **Editor**: adjust font, tab width, indentation detection, line numbers, word wrap, and **Diff Layout** (**Split** or **Unified**, `editor.diffLayout`).
- **Keyboard Shortcuts**: rebind commands; shortcuts can be scoped to which pane has focus, and pane-opening commands can be set to **Default**, **Pane** (`"popup": false`), or **Popup** (`"popup": true`) in `commands.keybindings`.
- **Intelligence** (**Settings → General → Intelligence**): turn the **On-Device Model** on or off, choose whether it predicts intent while you type and auto-generates commit messages, and pick **Draft Pull Requests With** (the on-device model or an agent CLI).
- **Agents, Profiles, Skills, and Voice**: configure default provider, permission level, and **Auto-Archive Minimized Chats** plus per-provider models, reasoning effort, advanced CLI options, and usage under **Settings → Agents**; manage folder-based account profiles under **Profiles**; inspect or open skill folders under **Skills**; and adjust Voice Mode under **Voice**. Click **Advanced** to show or hide the selected provider’s CLI options, including ones you’ve customized.
- **Shell Command** (**Settings → Environment**): **Add to PATH** links the `pre` command into `/usr/local/bin` so a terminal can open files and folders in Pre; **Remove** deletes the link. See *Folders and panes › Open from a terminal*.
- **Hosts** (**Settings → Hosts**): add, connect to and remove SSH hosts, and check their keys. Each workspace chooses where it runs with the location button, not here. See *Execution hosts*.
- **Diagnostics**: if a settings file contains an unknown key or invalid value, Pre ignores that entry and reports it in **Problems** and under **Settings → General → Settings Diagnostics**.

## On iPad

Tap **Settings…** in **Workspace (⋯)**. The layout and category names match the Mac, with the categories the iPad uses. Changes apply to every project on this iPad except for **Pinned Entries**, which belongs to the open project.

- **General**: whether utilities open as popups, and how many closed terminals to keep.
- **Sidebar**: the open project's pinned entries, the order of entries below the divider and how many closed ones show, as described [below](#sidebar).
- **Editor**: **Diff Layout**.
- **Keyboard**: shortcuts for the commands the iPad has. Tap **+** beside a command, choose where the shortcut applies if it isn't everywhere, then press the keys on a connected keyboard. **Esc** cancels and **Reset** restores the defaults. These shortcuts stay on this iPad. **Use Option as Meta in Terminals** is here too.
- **Hosts**: your execution hosts, then **This iPad's SSH Key**. **Hosts…** in **Home** and **Manage Hosts…** in the location button’s menu open it directly. See *Execution hosts › On iPad*.
- **Agents**: the agent, model, thinking effort and permission level new chats use, when idle chats move to past chats, usage limits, and each agent's settings. Chats run on the project's host, so the models and usage shown are that host's. Set up skills and voice on the Mac.
- **Profiles**: for each execution host, its [host profiles](08-chats.md#remote-host-profiles) and the one the open project uses. Agents run only on hosts here, so the Mac's folder-based profiles don't apply.
- **Git**: the author name and email for your commits, and saved credentials. **This iPad's SSH Key** jumps to the key in **Hosts**.

## Sidebar

### Pinned entries

On Mac, select **Workspace** in **Settings → Sidebar**. On iPad, open a project and go to **Settings → Sidebar**. You can also right-click a pinned row (touch and hold on iPad) and choose **Edit Pinned Entries…**.

Turn on tools such as **Find**, **Settings**, or **Worktrees** (Mac Git workspaces) to pin them before you open them. Turning off an optional tool unpins it. Turning off a default entry hides it until you open it again.

On Mac, drag a row by its name or handle. On iPad, drag the handle on the right. Other rows move aside as you drag. Open chats and terminals follow the position of the **Chat** and **Terminal** rows; the switches on those rows only affect the launchers. Pin or unpin individual files in the sidebar; they can't be sorted here.

Use **Reset** beside a changed entry to restore its default pin, visibility and position. **Restore Default Entries** resets the listed tools and their order for this workspace. Files and sessions you pinned stay pinned.

### Dynamic entries

Under **Settings → Sidebar**, **Dynamic Entry Order** sets how entries below the divider are ordered: **Groups by Recent Activity** (the default), **Entries by Recent Activity**, or **Custom Group Order** (move groups up or down yourself). You also choose how many closed dynamic entries appear. Entries currently open in a pane or popup, and files with unsaved changes, always appear and never count toward these limits. Entries with build errors or unreviewed agent changes fill the limited rows first.

| Entry type | Default visible closed entries |
| --- | --- |
| Recent files | 8 |
| Recent folders | 3 |
| Recent commits | 3 |
| Past chats | 3 |
| Past terminals | 1 |

The newest commits, terminals, and chats appear first, along with the most recently used files and folders. The unified input box (**⌘L**) still finds hidden items, including the latest 20 commits.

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
