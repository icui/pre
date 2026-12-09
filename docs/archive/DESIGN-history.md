# DESIGN.md history

Passages moved out of DESIGN.md on 2026-11-22 and 2026-12-09 because they record how the design got here rather than what it is.

## Version notes

**Version 1 (2026-11-21, decided).** The human finalized the high-level layout: one sidebar of smart entries with a unified input box at its bottom, and a main area. On 2026-11-22 the human moved the unified input box to the main area's title bar. Version 1 replaces both earlier layouts: the three-element layout (left panel with Files, Sessions and Changes pages, at commit `67246a4`) and the uncommitted draft that had fixed sidebar sections, a Suggested list and click open modes (popup, replace, split). Where they conflict with this document, this document wins.

**Revision (2026-11-21).** The human dropped Workspaces (saved main-area layouts) as not useful enough. Worktrees take their place as a lower-priority persistent entry (§3).

## Superseded

- **Proposed: model size.** Either the 3B or the 20B variant. The 3B runs on more Macs and responds faster; the 20B should judge intent better. Confirm the macOS release, the API and the eligible Macs for each before step 1, and record the deployment target in the plan’s Foundation.

Open question, answered: **Model facts and size.** 3B or 20B; which macOS release and Macs ship AFM3; API, context size and latency. This sets the deployment target.

## Review of version 1 (2026-11-21)

The design is simpler than both earlier drafts. One concept (the smart entry) covers everything in the sidebar, and one input box in the title bar handles both instant deterministic lookup and AFM3-interpreted intent (the intent preview) inside its popover sheet. That draws a clean line around the model: it never decides where anything opens, deterministic results never wait on it, and nothing it proposes runs without the user's confirmation.

- **Closing from the sidebar.** Live work asks first, closing collapses the row immediately, and ⌘Z undoes it.
- **Remembered location by drag is learnable.** It replaces the old modifier-click open modes, which were invisible. Show the drop-zone preview while dragging, and show where a click will open on hover or in the context menu.
- **Swipe right versus click.** Two ways to open (view and popup) are easy to explain. Make sure a mouse user gets the popup through the context menu or a modifier.
- **One input, two layers.** Merging the intent preview into the unified input box's popover sheet removes the choice between two places to type. Deterministic matches appear immediately while AFM3 intent preview resolves in the same popover behind a confirmation.
- **The model is now optional nearly everywhere.** That makes the 3B variant attractive: it widens the hardware range, and only the intent preview depends on intent quality. Measure its misreads on a scenario list with both sizes before choosing.
- **A mixed list must stay calm.** A stable top block makes the list learnable; the prototype decides whether a divider is also needed.
- **Fixed rules as the floor.** Design and test every surface with the model off first. A model regression then can't break the editor.

## Guidance from the version 1 review (archived 2026-12-09)

Design and test every surface with the model off first, so a model regression can't break the editor.

### Make delegation predictable

- Let a first-time user send a selection with an installed provider before asking them to create a profile. Remember their choice per workspace. Show the file and selected lines beside the draft as removable attachments. On a provider switch, preview exactly which transcript excerpt and attachments the next provider will receive.
- Start with one supervised preset. Before Send, describe its effective permissions in ordinary language, including whether edits can happen immediately and which actions can prompt. Base that description on capabilities verified for the installed provider. If the provider cannot enforce a requested restriction, explain that before launch and let the user choose how to proceed.
- Show separate answers to "Is it running?" and "Have I reviewed its edits?" A stopped or failed run can still have changes worth reviewing. Keep its transcript, changed files and last reported action reachable together after Stop.

### Design review around overlapping edits

- Distinguish a run's review from the workspace's Git changes. For example, if a developer had already edited a file before sending a prompt, the run review should start at the pre-run version. Git Changes should still show everything available to stage. Label a change "observed during this run" when its author is uncertain.
- Narrow the promise that agent changes can always be reverted. Preserve recoverable file versions and make a clean revert one action. If the developer edits the same lines afterward, show the pre-run, post-run and current versions and let them resolve the overlap without losing later work. Spell out which effects file recovery covers.
- Begin with one writing run per workspace and queue a second one with a visible reason (decided 2026-12-02: a chat that edits without asking waits for the other to finish, with Send Now and Cancel). Revisit isolated parallel runs when users need two independent changes underway. Any worktree design should explain where the result lives and how the developer brings it back, including what happens to pre-existing uncommitted edits.

### Test the layout before settling it

- Run the same short workflow in a wide window and a half-width window, with the model on and off. Select a function, ask for an edit, keep typing elsewhere, answer an approval, review two changed files, run a build and jump to its first error. Check whether the user can tell which chat needs them, predict where each click will open, get back to their editing position, and explain exactly what they are about to commit. Change whichever surface causes the first confusion.
- Count how often the user drags an entry to a new location, swipes away an entry and then searches for it again, and digs past the non-persistent entries. Those numbers show whether the curated order is helping.
