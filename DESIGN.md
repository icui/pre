# Pre design

This is a high-level design. It covers direction, structure and principles. Specific details (shortcuts, sizes, exact states, schemas) are decided when each feature is built in its PLAN.md step and recorded there.

**Status**: **Decided** items are agreed. **Proposed** items are open for discussion.

## Premise

In agentic work, a developer spends less time typing and more time **directing** tools, **supervising** their progress, **reviewing** what changed and **integrating** it (build, commit). Pre is organized around the questions the user keeps asking:

- Is anything happening, and does anything need me?
- What changed, and who changed it?
- What does the code say?
- What should happen next, and which tool should do it?

## Design goals

- **Minimalist and intuitive.** Content over chrome. Each concept has one home. Status appears where the eye already is.
- **Native macOS.** Use system controls, materials, menus and conventions (Finder, Xcode, Safari) before custom UI.
- **Gestures first, never gestures only.** Two-finger trackpad swipes are the primary way to navigate. Mouse, keyboard and menu equivalents always exist.
- **Most-used visible, rest on demand.** Frequently used surfaces stay visible with no toggling. Other surfaces appear when they have something to show.
- **The right AI tool for each task, with little friction.** Choosing a tool and attaching context should take almost no steps.
- **Human in the loop by default.** On out of the box; the human can choose to relax it.
- **Built to change.** New AI capabilities should fit in without a redesign.

## Window layout

```
┌──────────────┬──────────────────────────────────┬──────────────┐
│ Sidebar      │ Toolbar · activity                │              │
│              ├──────────────────────────────────┤  Agent       │
│ Now          │ Tabs                              │  (inspector) │
│ ──────────   │                                   │              │
│ Files        │ Editor / diff / review / thread   │              │
│ Changes      │                                   │              │
│ History      ├──────────────────────────────────┤              │
│ Threads      │ Terminal & output (on demand)     │              │
└──────────────┴──────────────────────────────────┴──────────────┘
```

- **Sidebar (left).** **Decided**: a native Finder-style source list.
  - **Proposed** structure: separate pages for Files, Changes, History and Threads, plus a "Now" area that is visible whenever something is running or needs the user.
  - Pages keep each list short; a single long list would mean constant scrolling.
- **Centre (Proposed).** Everything that can be opened is a tab: files, diffs, agent change reviews, threads, commits and output. New content types slot into the same model.
- **Agent (right, Proposed).** A system inspector showing the current thread and a composer. A thread can also open as a full tab.
- **Terminal and output (bottom, Proposed).** Hidden until needed. Its scope is set by PLAN.md step 13.
- **Status (Proposed).** An Xcode-style activity area in the toolbar replaces a dense status bar. When the user is in another app, notifications and a Dock badge say "needs you".

## Interaction

- Two-finger swipes do navigation: back and forward, and between sidebar pages and changed files. Motion follows the fingers and can be cancelled midway.
- Gestures respect the system's settings and Reduce Motion.
- Every gesture also has a mouse, keyboard and menu equivalent.
- Shortcuts follow Mac and Xcode conventions.
- Row actions appear on hover and in context menus, not as permanent buttons.

## AI model

- **Concepts (Proposed).**
  - **Providers**: installed agent CLIs.
  - **Profiles**: named presets of provider, model, autonomy and instructions, stored as data the user can edit.
  - **Threads**: conversations, managed like an inbox (running, needs you, ready for review, done).
  - **Runs**: one agent turn each. Each run produces a **change set** that can be reviewed and reverted without Git.
- **Different tools for different tasks.** The user can pick a profile on any message. Contextual actions ("fix this error", "review these changes", "ask about this selection", "draft a commit message") start a thread with the right profile and context already attached. Switching tools carries context over explicitly and visibly.
- **Fewer manual steps.** Context is attached automatically and shown, so the user removes what they don't want instead of collecting what they need. Follow-ups can be queued, reviews are offered when a run finishes, and the user is notified instead of having to watch.

## Human in the loop

On by default; the human can choose to turn it off.

- **Default.** Agents ask before consequential actions. Their edits are reviewed before a thread is considered done. Git and remote actions (commit, push, PR) are the human's. Provider permission settings are respected.
- **Relaxing.** The user can grant more autonomy, up to fully autonomous runs, at whatever scope they choose (thread, profile, workspace, global).
- **Fixed rules, whatever the setting.**
  - Only an explicit human choice relaxes a safeguard. Pre, an agent or a repo's configuration never does it on their own.
  - The current autonomy level is always visible.
  - Stopping is always one step away.
  - Agent changes can always be reverted.

## Built to change

- The UI shows what each provider says it can do, rather than assuming a fixed feature set.
- Unknown agent output still appears in a generic form, so new features are usable before they get a dedicated design.
- Profiles, sidebar pages and tab types are extensible lists, not a hard-wired layout.
- Pre doesn't duplicate configuration the providers own (models, tools, rules). Where a provider already offers a feature, Pre shows it rather than rebuilding it.
- A shared agent protocol (such as ACP) is a possible route to supporting many agents later.

## References

- **VS Code**: an agent sessions list and chat in a side panel.
- **Cursor**: a per-message model picker and agents as work items.
- **Zed**: a quiet, keyboard-first UI, multi-file review and external agents via ACP.
- **Kiro**: plans and specs as files that can be reviewed.
- **Finder and Xcode**: source list, navigators, inspector and activity area.
- **Safari**: swipe navigation.

Common things to avoid: dense status bars, panels nested inside panels, non-native chrome, and an editor that becomes secondary to chat.

## Open questions

1. Sidebar: separate pages plus a "Now" area, or one Finder-style list of sections?
2. Agent home: the right-hand inspector, or centre tabs as the default?
3. Default autonomy level, and which profiles ship built in.
4. Parallel agents: whether to isolate them (for example, Git worktrees) and when.
5. Terminal scope (PLAN.md step 13).
