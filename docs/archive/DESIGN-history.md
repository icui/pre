# DESIGN.md history

Passages moved out of DESIGN.md on 2026-11-22 because they record how the design got here rather than what it is.

## Version notes

**Version 1 (2026-11-21, decided).** The human finalized the high-level layout: one sidebar of smart entries with a unified input box at its bottom, and a main area. On 2026-11-22 the human moved the unified input box to the main area's title bar. Version 1 replaces both earlier layouts: the three-element layout (left panel with Files, Sessions and Changes pages, at commit `67246a4`) and the uncommitted draft that had fixed sidebar sections, a Suggested list and click open modes (popup, replace, split). Where they conflict with this document, this document wins.

**Revision (2026-11-21).** The human dropped Workspaces (saved main-area layouts) as not useful enough. Worktrees take their place as a lower-priority persistent entry (§3).

## Superseded

- **Proposed: model size.** Either the 3B or the 20B variant. The 3B runs on more Macs and responds faster; the 20B should judge intent better. Confirm the macOS release, the API and the eligible Macs for each before step 1, and record the deployment target in PLAN.md Foundation.

- **Row appearance during a swipe.** The sidebar and popup transition share one layout for the icon, title, detail and badge. The native list owns selection and keyboard navigation. The active popup’s sidebar row fades quickly to the system’s gray selection color and stays gray regardless of keyboard focus. Expanding or minimizing restores the native focus-dependent highlight.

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
