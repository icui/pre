# Plan

Track a workspace’s goal, prioritized steps, blockers, linked Markdown docs, decisions, open questions, and handoff log in the **Plan** pane. The plan works the same on Mac and iPad.

## Open or create a plan

**Plan** is a persistent entry near the top of the sidebar whenever a workspace folder is open. On the Mac it also appears in the **Go** menu and under **Workspace → Plan**. On iPad, choose **⋯ → Plan**; plan commands are in the **Plan** menu of the menu bar and in search. When a workspace has no plan yet, choose:

- **New Plan** — creates an empty plan immediately (with an optional goal) so you can edit everything directly.
- **Draft with Agent** — creates the plan and opens a Plan chat with the `plan` skill pinned so an agent can propose the goal, steps, and decisions. Use **+** in the composer to attach existing Markdown notes or specs.

In a Plan popup, creating a plan or adding a step, decision, question, or log entry keeps the plan in place. A chat started from the plan opens above it.

Plans are stored as one JSON file per item. Saving a plan file in Pre updates the Plan pane. Edits to a committed plan appear in Changes. On iPad, changes made outside Pre appear when you return to the app or pull down on the plan.

## Local vs. committed plan folders

| Storage mode | Location | Git & worktree behavior |
| --- | --- | --- |
| **Local (default)** | `<main-checkout>/.pre/plan/` | Untracked by Git; shared across linked worktrees |
| **Committed** | Workspace-relative folder (e.g. `docs/plan/`) | Version-controlled with the repo; each linked worktree follows its branch |

To switch between local and committed storage:

1. Choose **Workspace → Plan → Move Plan…** (or click the folder label in the Plan pane header, or **Settings → General → Workspace → Move Plan…**).
2. Enter a workspace-relative folder such as `docs/plan` (or `.pre/plan` to move back to local storage).
3. Fresh clones and `pre-mcp` discover `docs/plan/` and `plan/` automatically. For any other folder (such as `specs/roadmap/`), Pre writes a small committed `.pre-plan` pointer file at the repository root.

Pending agent proposals and chat-to-step links always stay local in `.pre/plan-local/` and `.pre/chats/`.

## Steps, grouping and reordering

Active steps are grouped into four sections:

| Group | Included steps |
| --- | --- |
| **Now** | Steps marked **Started** or **Blocked** |
| **Next** | Normal-priority **To Do** steps |
| **Later** | **Low** or **Future** priority steps and **Deferred** steps |
| **Done** | Completed steps (use **Archive Done** to move them to **Archive**) |

Click a step to edit its **Title**, **Instruction**, **Completion Check**, and **Notes**, set **Status** and **Priority**, add **Blockers**, link **Docs**, and jump to related **Decisions**, **Open Questions**, **Log Entries**, and **Chats**. In a wide Plan pane, step details appear side by side with the list. In a narrow Plan pane, the list opens full-height first and clicking a step opens its details below in a vertical split; click the close button (**×**) in the detail header or click the selected step again to collapse it. On iPad, the details replace the list instead; tap **Steps** to go back. Drag the divider to resize the sections; Pre remembers the divider position separately for each layout. Use the **Open as Popup** button, the row context menu, or **⌥**-click / **⌘**-click whenever you want to open a step separately. Drag a step onto another step or group header to reorder or move it across groups (or use **Move Up** / **Move Down** in the step’s **⋯** or context menu, or **Move Step Up** / **Move Step Down** in the **Plan** menu or **⌘L**).

On iPad, touch and hold a step to drag it, swipe right to mark it done, and swipe left to archive or delete it.

Click **Start in Chat** (or **Workspace → Plan → Start Step in Chat**) to open a CLI-agent chat linked to that step; the agent reads the step’s full details and current state through `pre-mcp`. Use the arrow beside **Start in Chat** to pick a specific model for that chat.

After a turn in a step-linked chat, click **Mark Step … Done…** under the reply. Edit the drafted log entry, or clear it to mark the step done without one, and click **Mark Done** to save immediately. Press ⌘Z in the Plan pane to undo both together. To have the agent check the step first, use the arrow (touch and hold the button on iPad) and choose **Ask Agent to Check and Propose…**. This sends a new message and leaves proposed changes for you to accept or reject; Control-click the sent message and choose **Show Original Prompt** (on the Mac) to inspect the exact instruction.

When a **Next** handoff note or **Needs Your Check** items exist, a **Current State** card appears at the top of the **Steps** list. Check off items inline with their checkboxes, or click **Done** to clear **Next** (**⌘Z** undoes either). Click **Handoff Log ›** to edit the full **Summary** or add dated log entries.

## Docs, Decisions, Log and Archive

Switch sections using the bar at the top of the Plan pane:

| Section | What you manage there |
| --- | --- |
| **Overview** | Edit the goal title in place and expand **Intent** for longer Markdown notes |
| **Docs** | Link workspace-relative Markdown files (such as `DESIGN.md`); click to open as a popup |
| **Decisions** | Record **Decisions** (**Decided**, **Proposed**, **Deferred**) and **Open Questions** linked to steps |
| **Log** | Edit **Current State** (**Summary**, **Next**, **Needs Human Check**) and add dated **Handoff Log** entries |
| **Archive** | Browse archived steps, docs, decisions, questions, and log entries; **Restore** or **Delete** them |

## Changes proposed by agents

Claude Code, Codex, and Antigravity chats can read the plan and propose changes through Pre’s plan tools, even at the **Plan** permission level. Each proposal appears in the chat right after the message that created it (and at the top of the Plan pane while pending) as operations such as `Mark Step Done: 3` or `Add Log Entry: …`.

- Click **Accept** or **Reject** per operation, or **Accept All** / **Reject All** (**⌘Z** undoes an accepted change).
- An operation whose target item changed since it was proposed is marked **Out of date** and can only be rejected.
- On iPad, the agent runs on the project’s host and reaches the plan through Pre, so its proposals arrive while Pre is connected to the host.

Ask an agent to add a step first, last, or immediately before or after an active step. For example, “Add a review step after step 3.” Accepting that one change creates and places the step. Without a location, new steps go at the end of the active order.

## Agents outside Pre

Agents you run in an external terminal can use the same plan tools via the `pre-mcp` binary inside `Pre.app`. Outside a Pre chat, their changes apply immediately and the Plan pane reloads. For example, in `.mcp.json` (use the full path to wherever `Pre.app` is installed, such as `/Users/you/Applications/Pre.app`; `~` isn't expanded):

```json
{
  "mcpServers": {
    "pre": {
      "command": "/Applications/Pre.app/Contents/Helpers/pre-mcp",
      "args": ["--workspace", ".", "--agent", "claude"]
    }
  }
}
```

## Undo and commands

Every Plan action—adding, deleting, reordering, status changes, linking docs, decisions, questions, log entries, moving the plan folder, archiving done steps, and archiving the plan—is available in **Workspace → Plan** (the **Plan** menu on iPad) and **⌘L**. Choosing **Archive Plan** moves the active plan’s JSON files into `.pre/plan-archive/<date-slug>/` alongside a generated `PLAN.md` summary and resets the Plan pane so you can start a fresh plan. Press **⌘Z** (and **⇧⌘Z** to redo) to undo Plan pane changes once focus leaves a text field.
