# Chats

Ask a question about your code, or about how Pre works, without leaving the window. Each chat is an entry in the sidebar.

## Start a chat

Click **Chat** in the sidebar, or choose **File → New Chat** (⌘K). If a file is open, the chat opens beside it. You can also:

- Right-click a file in the sidebar and choose **New Chat with File**.
- Right-click in the editor and choose **New Chat with Selection**.
- Type a question in the unified input box (⌘L) and choose **Ask in New Chat**. With the on-device model on, press Tab to get a suggestion; it can send the question to an active chat you name (see On-device intelligence).
- Click **Ask in Chat** (the speech bubbles) in the Find in Files header or the Problems view, or press ⌘K while one of them is focused. The chat gets the search and its matched lines, or every problem with its file and line, errors first. Very long lists are cut off, and the attachment says how many files or problems it left out.

Press Esc in the message field to release keyboard focus and keep your draft. Click the field to resume typing.

## Add context to a draft

Pre automatically includes the other views open in your window. The pills above the message field show the sources. Open editors contribute their selection or current file text, including unsaved edits. Find, Problems, Plan, terminals and builds contribute their current results or output. Select text in a terminal or build to send just that text instead; its pill shows the view's name and a short preview, such as `zsh · “swift build…”`. Other views contribute their names. The on-device model fits attachments to its context budget.

Click a suggestion’s **×** to dismiss it in this chat until you close and reopen the source view. Unpinned context has a light fill and dashed outline. Click the pill to keep its current snapshot for future messages, even after the source closes or you reopen the workspace. Click the filled pill to unpin it. Selecting different text in the same file adds a new suggestion alongside the pinned excerpt.

Right-click in an editor, on a sidebar file, on a Find match, or on a Problems row and choose **Add to Chat**. Pre pins the item to the active chat. If several chats are active, choose a title. If none are active, Pre opens a new draft.

Click **+** beside the message field to attach the last editor selection, current Find results, current Problems, or a workspace file. Type part of a path to narrow the file list. Choosing a file captures its current text, including unsaved editor changes.

Manually added context starts pinned, including items chosen through **+**, **New Chat with File**, **New Chat with Selection**, and **Use Again**. Unpin a manually added item to keep it for the next message only.

## Send, follow up and stop

Press Return to send. While a reply is streaming, anything you send is queued and goes out when the reply finishes. Antigravity and Codex are the exceptions: they take the message into the running reply (see below), unless you switch modes mid-reply, in which case the message queues with the mode selected when you pressed Return. Later mode changes apply to later messages. Press Stop (⌘.) to end a reply early. The partial reply stays, and any queued messages return to the message field.

Code in a reply has a **Copy** button.

## Modes, skills and providers

Two buttons next to the message field decide how the next message is answered:

- The **model button** picks who answers: **On-Device** (Apple's on-device model), a **Claude Code**, **Codex** or **Antigravity** model, or **Fixture** under Prototype, which plays back a recorded reply so you can try chats without a model.
- The **mode menu** picks how it works:
  - **Ask** — answers questions. Read only.
  - **Plan** — pins the bundled `plan` skill so replies include a goal, ordered steps and blockers that you can save as the project plan (see below). Read only.
  - **Code** — reads files, runs commands and edits, as the agent's permission settings allow. It starts the chat with Claude Code.

In the model picker, choose **Configure Models…**. Scroll through **Model visibility** and use the switch beside each Claude Code or Codex model to show or hide it across chats. **Done** stays available below the list and returns you to the picker. Hiding a model preserves the choice in chats already using it. When a vendor catalog refreshes, new models appear automatically and Pre drops visibility preferences for retired models.

Any mode works with any provider that can do what it needs. Ask and Plan work on device, on Claude Code, on Codex and on Antigravity. On Claude Code, a read-only mode runs in plan mode with the edit tools and shell turned off, so it can't change anything even if you click Allow. On Antigravity, a read-only mode sends your message only after Antigravity confirms Plan mode, and Pre declines every permission request except reading, searching and thinking. The on-device model can't edit, so Code is grayed out for an on-device chat.

You can change the mode on any message. You can change the provider only before the first message, because the chat keeps that provider's session. Picking the on-device model while Code is selected switches the mode to Ask. A new chat starts with **Settings → Agents → New Chat Mode** (Ask when empty) and with the mode's suggested provider, otherwise **Default Provider**. The on-device model is used only while it's available; otherwise the chat starts with Fixture.

### Customizing modes and skills

Reusable instructions live as **skills** (`SKILL.md` files with `name` and `description` frontmatter) instead of growing the mode list. Pre loads skills from:

- Bundled skills (such as `plan`) inside Pre.app
- `~/Library/Application Support/Pre/skills/<name>/SKILL.md` for global skills
- `.pre/skills/<name>/SKILL.md` and `.agents/skills/<name>/SKILL.md` in your workspace (workspace skills override global and bundled ones with the same name)

Pre exposes its skills to each provider in the way that provider supports: Claude Code receives host skill folders with `--plugin-dir` alongside pinned mode instructions; Codex receives host skill roots on startup and file-backed pinned skills on each turn; Antigravity receives pinned skill text in the prompt; and the on-device model receives pinned skills plus matching skills picked to fit its context budget.

To customize **Ask**, **Plan**, or **Code** — for example, to set a suggested provider, default model, effort, or comma-separated **Pinned skills** — open **Settings → Agents → Chat Modes** and click **Customize** or **Edit**. Nothing is written until you click **Save**; **Cancel** keeps the saved version. Customizations are stored in `agent.chatProfiles`, globally or in `.pre/settings.json`. Instruction-only custom entries in `agent.chatProfiles` are loaded as skills automatically:

```json
"agent.chatProfiles": [
  {"name": "Plan", "autonomy": "readOnly", "skills": ["plan"], "provider": "claude", "model": "opus"}
]
```

## Claude Code

Pick a Claude model from the model button, or the **Code** mode, to chat with Claude Code. It runs in the window's main folder with your own Claude settings, can read the reference folders, and with the Code mode reads files, runs commands and edits there. Before the first message, the chat says what it may do: plan mode for Ask and Plan, otherwise the permission mode set in **Settings → Agents → Claude Permission Mode**. When Claude wants to do something that needs your approval, such as running a command, the chat shows what it wants to do with **Allow**, **Deny**, and **Allow for Session** when Claude offers a session rule. The sidebar row shows a needs-you badge, and the reply waits for your answer. To decline everything that would ask instead, turn off **Settings → Agents → Claude Interactive Approvals**. Follow-ups continue the same Claude session, also after Pre restarts. Each Claude chat keeps its own Claude process so follow-ups start without relaunching. Idle Claude chat processes stop after **Settings → Agents → Claude Idle Timeout** (15 minutes by default; set to Off to keep them running until the chat or window closes), and resume automatically on your next message. Pre also stops them when you finish the chat, close the window, or quit. Stop interrupts that chat's reply and keeps its process, so your next message goes out as soon as Claude has stopped. If Claude doesn't stop within a few seconds, Pre ends the process, and your next message starts a new one that picks up the conversation. Changing the chat's model or mode also starts a new process that picks up the conversation. **Allow for Session** appears for edit approvals when Claude proposes switching this session to Accept Edits; later edits in the session then go ahead without asking.

### Model and thinking effort

The model button shows the model the next message uses, such as **Fable 5.2 · High**, or **Claude** for Claude Code's default. Click it to pick a model and drag the **Thinking effort** slider. The list comes from your Claude Code install and updates after each reply. Before the first reply it shows Claude's short names (Opus, Sonnet, Fable, Haiku). **Default** leaves the choice to Claude Code. A change applies from the next message, also in the middle of a chat, and is saved with the chat.

A new chat starts with its mode's model and effort, if the mode sets them, otherwise with **Settings → Agents → Claude Model** and **Claude Reasoning Effort**. To give a mode defaults, fill in **Default model** and the effort menu in **Settings → Agents → Chat Modes**, or add them in settings:

```json
"agent.chatProfiles": [
  {"name": "Code", "autonomy": "edits", "provider": "claude", "model": "fable", "effort": "high"}
]
```

If Claude Code isn't signed in, the chat shows **Sign In…**. It runs `claude auth login` in a terminal; send your message again when that finishes. If Pre can't find `claude`, install Claude Code or set **Settings → Agents → Claude Binary**.

When you ask how Pre works (for example "How do I configure a build task?"), the matching section of this guide is passed along, and the message shows a **Guide** pill naming it. Requests about your own project, such as "Plan a notes app with editing and search", get no guide text.

## Plan your project

Pick the **Plan** mode and describe what you want to build. The reply lists a goal, steps in priority order with how to tell each is done, and blockers. Ask for changes until it looks right, then click **Save as Project Plan** under the reply. Pre writes it to `.pre/plan.md`; if a different plan is already saved, it asks before replacing it, and steps with the same title keep their status.

A saved plan appears as **Plan** near the top of the sidebar, with the next step under it, so you can see where you left off after reopening the project. Open it to see the goal, every step and the blockers:

- Click a step's circle to mark it done, or click again to undo.
- Click **Start in Chat** to open a chat with that step, how to tell it's done, and the goal in the message field. Pick a mode and press Return to send. The step shows as **Started**.
- Click **Revise in Chat** to open a Plan chat with the saved plan attached.
- Click **Open plan.md** to edit the file directly; the Plan view follows your edits.
- Click **Delete Plan…** to remove it. Chats about the plan stay.

```text
Goal: Ship a small notes app

Steps:
1. [x] List notes — Done when: the list shows saved notes
2. [~] Edit a note — Done when: changes survive a relaunch
3. [ ] Search notes — Done when: typing filters the list

Blockers:
- None
```

In `plan.md`, `[x]` marks a done step and `[~]` a started one.

## Status in the sidebar

While no chat is active, the sidebar shows a pinned **Chat** entry, just like **Terminal**. Click it to start a chat, which then takes its place. An active chat stays pinned near the top of the sidebar. Its badge shows a spinner while it runs, an eye when it reported edits you haven't reviewed, and a warning when it failed. Click **Mark as Reviewed** in the chat to clear the eye.

Choose **Finish Chat** from the row's context menu, swipe left on it, or close its view with ⌘W or ×, to move it to past chats below the separator. Click − (Minimize to Sidebar) to put the view away and keep the chat active. Its transcript stays readable. If a reply is still running, swiping shows **Stop** and closing the view asks first; confirm to stop the reply and finish the chat. Swiping left on a past chat removes it.

Swiping left on the **Chat** entry shows **Hide**. Choose **File → New Chat** to get a chat again.

## Saved chats

Chats in a folder are saved in its `.pre/chats/` folder, one file per chat, so active and past chats come back with their transcripts when you reopen the folder. A reply that was still running when Pre quit comes back stopped, with the note “Stopped when Pre quit.” Removing a past chat deletes its file. Pre saves a chat once you send a message or pin context. If a saved CLI session is no longer available when you resume a chat, Pre starts a fresh session with your recent transcript automatically.

Choose a terminal or build from the chat composer’s **+** menu, or right-click its sidebar entry and choose **Add to Chat**. The attachment captures the latest 12,000 characters of output at that moment. Expand **Terminal History** to choose a saved session by folder, closing time, and command when available.

## Chat with Codex

Open a workspace folder, start a chat, and choose a model under **Codex** in the model picker. Pre reads the installed CLI’s local model catalog when you open the picker. Choose **Codex Default** to let the CLI select its model. If the catalog is missing, you can still use the default or set **Codex Model** and **Codex Reasoning Effort** in Settings. Use the thinking-effort slider to choose a level supported by the selected model. Model and effort changes apply to the next message. Ask and Plan use the read-only sandbox. Code uses **Settings › Agents › Codex Sandbox**. Codex streams its reply, commands and edits as they arrive. When it asks before a command or edit (see **Codex Approval Policy** in Settings), the chat shows **Allow**, **Deny**, and **Allow for Session** when Codex offers it, and the reply waits for your answer. When Codex offers no way to decline and carry on, Deny also stops the reply. In Ask and Plan, Pre declines without asking. A message you send while Codex is replying (the message field says **Add to the reply**) joins the running turn, unless you switched modes mid-reply. Send a follow-up to continue the thread. Switching between Ask, Plan, and Code keeps the same Codex thread and applies the new sandbox on the next message. Click Stop to interrupt that chat's turn; other chats keep going.

All Codex chats in a window share one `codex app-server` process. It starts with the first message, restarts with the next message if it stops unexpectedly, and ends when you close the window or quit Pre (or after **Settings → Agents → Codex Idle Timeout** when enabled; Off by default).

Set **Codex Model** and **Codex Reasoning Effort** to choose defaults in Settings. If the chat shows **Sign In…**, click it to run the configured Codex binary’s login command in a terminal, then send your message again.

## Chat with Antigravity

Open a workspace folder, start a chat, and choose a model under **Antigravity** in the model picker. Pre runs the installed Antigravity CLI (`agy acp`) in the window’s main folder, with the permission settings you chose in Antigravity itself. **Antigravity Default** uses the model chosen in Antigravity, or **Settings › Agents › Antigravity Model** and **Antigravity Reasoning Effort** when set. After your first Antigravity chat, the picker lists your account’s models, such as Gemini 4 Neon. The thinking-effort slider offers the levels that model supports. Model and effort changes apply to the next message. Replies stream in as they’re written, and the chat lists each file Antigravity edits and each command it runs.

When Antigravity asks before an edit or a command, the chat shows **Allow**, **Deny**, and **Allow for Session** when offered, and the reply waits for your answer. With Ask or Plan, Pre switches Antigravity to Plan mode and declines edits and commands without asking, listing them in the chat; switching back to Code restores Antigravity’s default mode. Send a follow-up to continue the same Antigravity conversation. While a reply is still running, the message field says **Add to the reply**. What you send there goes to Antigravity right away, and it reads it after its current step, so you can steer the reply without stopping it, unless you switched modes mid-reply. All Antigravity chats in a window share one Antigravity process, so follow-ups start quickly. Pre starts it with your first message and stops it when you close the window or quit Pre (or after **Settings → Agents → Antigravity Idle Timeout** when enabled; Off by default). If it quits unexpectedly, your next message starts it again and picks up the conversation. Click Stop to interrupt the turn. Other chats keep going.

If the chat shows **Sign In…**, click it to run `agy acp --login` in a terminal, then send your message again. If the CLI isn’t on your PATH, set **Settings › Agents › Antigravity Binary**.
