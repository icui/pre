# Plan system design (steps 19f–19i)

Agreed with the human on 2026-11-29. It replaces the first 19f idea, which would have parsed and edited `PLAN.md`-style Markdown in place.

## Why

The human's issues with the current plan system (`ProjectPlan`, `.pre/plan.md`, Save as Project Plan):

1. A plan can only start from a chat; there's no obvious entry point for the person.
2. Updating it relies on an agent knowing the full context and rewriting the whole plan, so it isn't controllable.
3. Manual control means editing Markdown by hand, which is inconvenient and error-prone.
4. Progress, history and related material such as design decisions aren't organized.

`PLAN.md` and `HANDOFF.md` are this project's own convention, not a standard, so Pre shouldn't be built around them.

## Decisions

- **Structured store, no generated Markdown, zero backward compatibility.** The plan is JSON, one file per item, with long text as Markdown strings. Pre generates no Markdown files and replaces `ProjectPlan` / `.pre/plan.md` cleanly — write **zero** legacy `.pre/plan.md` parsers, schema-migration shims, or repo-specific Markdown importers in `EditorCore` or `Pre` (see `AGENTS.md`).
- **Linked supplementary docs.** Long-form design specs and reference documents (such as `DESIGN.md` or `docs/*.md`) stay ordinary Markdown files in the repository rather than being shredded into JSON or stuffed into `AGENTS.md`. The plan store tracks a **Docs** list (workspace-relative paths, optional title/note, and optional `stepIDs`), shown in the Plan pane (clicking opens the file in a regular editor pane) and exposed by `pre-mcp`. Atomic **Decisions** and **Open Questions** still live in the structured store.
- **Local by default, movable to a committed folder (19i).** By default it lives in the main checkout's `.pre/plan/` (`.pre/` stays out of Git, and worktree windows / `pre-mcp` share the main checkout's plan). In 19i, a Plan Folder setting (`plan.folder`) and `Move Plan…` let a repo move the plan into a committed folder (such as `docs/plan/`), where it follows the branch and fresh clones / `pre-mcp` discover it without relying on gitignored `.pre/settings.json`. Local-only state (pending chat proposals, local chat links) stays in `.pre/`.
- **Typed operations and in-memory undo.** Every change, from the Plan pane or an agent, is a typed operation (add, edit a field, set status, move, link, add log entry, archive) that stamps `updatedAt` and `updatedBy` on touched items. Undo (`⌘Z`) is standard in-memory session undo for Plan pane edits and accepted chat proposals — no persisted operation-log file (keeping committed plans Git-merge friendly; Git and the Handoff Log cover history).
- **Clean link direction.** Store `stepID` on local chat metadata (`ChatArchive` in `.pre/chats/`), never chat IDs inside plan JSON. Store optional `stepIDs` on Docs, Decisions and Log entries in plan JSON so a step's detail view can cross-reference them cleanly without leaking local state into Git.
- **The Plan pane is the editor (19g).** It's always available, works without a chat (New Plan / Draft with Agent), and groups steps as Now / Next / Later / Done, alongside Docs, Decisions, Log and Archive. All sections are editable in place, not just steps.
- **Agents go through MCP only (19h).** A bundled stdio MCP server (`pre-mcp`) in `Pre.app` is the single interface for CLI agents (no `pre plan` CLI); on-device AFM3 calls `EditorCore` in-process. Agents never edit the store's files. Inside Pre, each provider session receives `pre-mcp` automatically in propose mode (`--mcp-config` for Claude, `-c mcp_servers` for Codex, `mcpServers` for Antigravity ACP), so Read-only / Plan chats can read and propose without shell access, and each proposed operation is accepted or rejected on its own. Outside Pre, agents connect to the same `pre-mcp` server in direct mode (see below). Delegation sends only the step and its related context (including linked doc paths), and finishing a delegated turn shows a quiet secondary action to propose marking the step done with a log entry rather than interrupting review.
- **Chats stay local** and aren't part of the plan.
- **One-time repo cutover in 19i (outside the app).** `PLAN.md` and `HANDOFF.md` stay this repo's working documents until 19i. At cutover, convert this repo's `PLAN.md`, `HANDOFF.md` and their archives once into a committed plan folder (via `pre-mcp` or a throwaway script deleted immediately after — never inside `EditorCore` or `Pre`), link `DESIGN.md` and `docs/archive/DESIGN-history.md` under Docs, switch `CLAUDE.md` to `pre-mcp`, and remove `PLAN.md`, `HANDOFF.md`, `docs/archive/PLAN-completed-steps.md` and `docs/archive/HANDOFF.md`.

## Decided after review (2026-11-29)

- **Zero backward compatibility or migration code.** Drop `.pre/plan.md` and repo-specific Markdown importers completely from `EditorCore` and `Pre`. For this repo's own cutover in 19i, convert `PLAN.md`/`HANDOFF.md` once outside the app (steps in the Done list and `docs/archive/PLAN-completed-steps.md` become done).
- **MCP-only for agents (no `pre plan` CLI).** Both in-Pre chats and external agents use the bundled `pre-mcp` stdio MCP server. Changes from external agents outside a Pre chat apply directly (stamping `updatedAt`/`updatedBy` and reloading via the folder watcher); proposals inside a Pre chat wait to be accepted (propose mode).
- **In-memory undo only (no persisted ops log).** `⌘Z` undoes Plan pane edits and accepted chat proposals in memory; external edits don't need Plan-pane undo (Git handles revert for committed plans).
- **Keep `DESIGN.md` as a linked repo doc (Option 1).** Long-form specs stay Markdown files in the repo, linked from the plan's Docs list (and linkable to steps) rather than flattened into intent prose or duplicated as JSON decisions.
- **Move to a committed folder before removing the old planning files (19i).** Plan Folder setting moved from step 27 to step 19i so this repo's plan is committed before removing `PLAN.md`, `HANDOFF.md`, `docs/archive/PLAN-completed-steps.md` and `docs/archive/HANDOFF.md` and switching `CLAUDE.md` to `pre-mcp`. `DESIGN.md` (and `docs/archive/DESIGN-history.md`) stay in the repo as linked docs; Git history keeps the removed files.
