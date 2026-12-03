# Plan

Track a workspace’s goal, prioritized steps, blockers, linked Markdown docs, decisions, open questions, and handoff log in the **Plan** pane.

## Open or create a plan

**Plan** is a persistent entry near the top of the sidebar whenever a workspace folder is open, and appears in the **Go** and **Plan** menus.

When a workspace has no plan yet, the Plan pane offers two ways to start:

- **New Plan** — creates an empty plan immediately (optionally with the goal you typed) so you can edit everything directly without starting a chat.
- **Draft with Agent** — creates the plan (with the goal you typed, or the folder name) and opens a Plan chat with the `plan` skill pinned, so the agent can propose the goal, steps and decisions. Use **+** in the composer to attach existing Markdown notes or files you want the agent to read while drafting.

Plans are stored as one JSON file per item in the main Git checkout’s `.pre/plan/` folder by default, or in a committed folder you choose. Outside edits reload automatically.

## Local vs. committed plan folders

By default, a plan stays local in `<main-checkout>/.pre/plan/` (untracked by Git) and linked Git worktrees share it.

To version-control a plan with the repository:

- Choose **Plan → Move Plan…** (or click the folder label in the Plan pane header, or **Move Plan…** under **Settings → General → Workspace**) and enter a workspace-relative folder such as `docs/plan` (or pick one with **Choose Folder…**).
- You can also set **Plan Folder** (`plan.folder`) directly under **Settings → General → Workspace** before creating a plan.
- Pending agent proposals and chat-to-step links always stay local in `.pre/plan-local/` and `.pre/chats/`.
- A committed plan follows its Git branch, so each linked worktree sees its own branch’s plan.
- Fresh clones and `pre-mcp` discover committed plans in `docs/plan/` or `plan/` automatically without needing `.pre/settings.json`. If you choose another folder (for example `specs/roadmap/`), Pre writes a small committed `.pre-plan` pointer file at the repository root so fresh clones and `pre-mcp` find it too.
- To move a committed plan back to local storage, choose **Move Plan…** and enter `.pre/plan`.

## Steps, grouping and reordering

The **Steps** section groups active steps into four sections:

- **Now** — steps marked **Started** or **Blocked**.
- **Next** — normal-priority **To Do** steps.
- **Later** — **Low** or **Future** priority steps and **Deferred** steps.
- **Done** — completed steps, with an **Archive Done** button to move them to **Archive**.

Click a step to open its detail view and edit its **Title**, **Instruction**, **Completion Check**, and **Notes** in place. Use the **Status** and **Priority** menus to update progress, add **Blockers** (with an optional blocker note), link workspace **Docs**, and jump to related **Decisions**, **Open Questions**, **Log Entries**, and **Chats**.

Drag a step onto another step or group header to reorder it within a group or move it across groups. You can also use **Move Step Up** and **Move Step Down** in the step’s toolbar, context menu, **Plan** menu, or unified input box (⌘L).

Click **Start in Chat** (or choose **Plan → Start Step in Chat**) to open a CLI-agent chat linked to that step with a short prompt naming the step’s ID and title; the agent reads the step’s full details and current state through `pre-mcp`. Use the arrow beside **Start in Chat** to choose a model for this chat. Clicking the button itself uses your default chat settings.

## Docs, Decisions, Log and Archive

Switch between sections using the bar at the top of the Plan pane:

- **Overview** — click the goal title at the top to edit it in place, and expand **Intent** to edit longer Markdown notes.
- **Docs** — link workspace-relative Markdown files (such as `DESIGN.md`) by typing a path or choosing **Choose File…**. Click a doc’s title or **Open** to open it in a regular editor pane.
- **Decisions** — record **Decisions** (**Decided**, **Proposed**, or **Deferred**, with optional date and linked steps) and **Open Questions** in place.
- **Log** — edit **Current State** (**Summary**, **Next**, and **Needs Human Check** items) and add dated **Handoff Log** entries linked to steps.
- **Archive** — view archived steps, docs, decisions, questions, and log entries, and **Restore** or **Delete** them.

## Changes proposed by agents

Claude Code, Codex and Antigravity chats can read the plan and propose changes through Pre's plan tools, even at the Plan permission level. A proposal shows in the chat right after the message where the agent made it, like a change card, and at the top of the Plan pane while it waits, as a list of operations such as `Mark Step Done: 3` or `Add Log Entry: …`. Under each operation you see the text it would write, such as a new instruction or completion check. A field it would empty shows `(empty)`, and **Show More** reveals long text. Click **Accept** or **Reject** on each one, or **Accept All** / **Reject All**. Accepting applies that one change (⌘Z undoes it), and rejecting leaves the plan unchanged.

An operation whose item changed after the agent proposed it is marked **Out of date** and can only be rejected. Ask the agent again if you still want the change.

After a turn in a chat started from a step, a quiet **Propose Marking Step … Done…** link under the reply asks the agent to propose marking the step done, with a log entry.

## Agents outside Pre

Agents you run yourself can use the same tools through the `pre-mcp` server inside `Pre.app`. Outside a Pre chat, their changes apply immediately, the plan items show the agent as their editor, and the Plan pane reloads. For example, in a project's `.mcp.json`:

```json
{"mcpServers": {"pre": {"command": "/Applications/Pre.app/Contents/Helpers/pre-mcp",
                        "args": ["--workspace", ".", "--agent", "claude"]}}}
```

## Undo and commands

Every Plan action — adding, deleting, reordering, status changes, linking docs, adding decisions, questions, or log entries, moving the plan folder, and archiving done steps — is available in the **Plan** menu and the unified input box (⌘L).

Press **⌘Z** (and **⇧⌘Z** to redo) to undo Plan pane changes within the current session. While typing in a text field, ⌘Z undoes keystrokes in that field; once focus leaves the field, ⌘Z undoes the committed plan change.
