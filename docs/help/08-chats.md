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

Press Return to send. While a reply is streaming, anything you send is queued and goes out when the reply finishes. Press Stop (⌘.) to end a reply early. The partial reply stays, and any queued messages return to the message field.

Code in a reply has a **Copy** button.

## Profiles

A profile decides who answers and how. Use the menu next to the message field to pick one:

- **Ask** — Apple's on-device model. It sees only your message, the attached context and earlier messages in the chat. It can't open files or run commands.
- **Plan** — the on-device model, asked to reply with a goal, ordered steps and blockers that you can save as the project plan (see below).
- **Claude** — the Claude Code CLI installed on your Mac (see below).
- **Fixture** — plays back a recorded reply, so you can try chats without a model.

You can switch profiles before any message. After the first message, the menu offers only profiles with the same provider. A new chat starts with **Ask** while the on-device model is available, otherwise **Fixture**.

To add your own, open **Settings → Agents → Chat Profiles** and click **Add Profile**, or **Customize** on a built-in one. Give it a name, a provider and instructions; the instructions are added to every message sent with it. Click **Edit** on a profile to change it. Nothing is written until you click **Save** (or press Return in the name field); **Cancel** closes the form and keeps the saved version. **Customize** and **Add Profile** open the same form, and the profile is added on **Save**. **New Chat Profile** picks the profile new chats start with. Profiles are stored in `agent.chatProfiles`, globally or in the workspace's `.pre/settings.json`:

```json
"agent.chatProfiles": [
  {"name": "Reviewer", "provider": "onDevice", "instructions": "Point out bugs first."}
]
```

## Claude Code

Pick the **Claude** profile to chat with Claude Code. It runs in the window's main folder with your own Claude settings, can read the reference folders, and reads files, runs commands and edits there. Before the first message, the chat says what it may do under the permission mode set in **Settings → Agents → Claude Permission Mode**. When Claude wants to do something that needs your approval, such as running a command, the chat shows what it wants to do with **Allow** and **Deny**. The sidebar row shows a needs-you badge, and the reply waits for your answer. To decline everything that would ask instead, turn off **Settings → Agents → Claude Interactive Approvals**. Follow-ups continue the same Claude session, also after Pre restarts.

### Model and thinking effort

The button next to the profile menu shows the model the next message uses, such as **Fable 5.2 · High**. Click it to pick a model and drag the **Thinking effort** slider. The list comes from your Claude Code install and updates after each reply. Before the first reply it shows Claude's short names (Opus, Sonnet, Fable, Haiku). **Default** leaves the choice to Claude Code. A change applies from the next message, also in the middle of a chat, and is saved with the chat.

A new chat starts with its profile's model and effort, if the profile sets them, otherwise with **Settings → Agents → Claude Model** and **Claude Reasoning Effort**. To give a profile defaults, fill in **Default model** and the effort menu in **Settings → Agents → Chat Profiles**, or add them in settings:

```json
"agent.chatProfiles": [
  {"name": "Deep Work", "provider": "claude", "model": "fable", "effort": "high"}
]
```

If Claude Code isn't signed in, the chat shows **Sign In…**. It runs `claude auth login` in a terminal; send your message again when that finishes. If Pre can't find `claude`, install Claude Code or set **Settings → Agents → Claude Binary**.

When you ask how Pre works (for example "How do I configure a build task?"), the matching section of this guide is passed along, and the message shows a **Guide** pill naming it. Requests about your own project, such as "Plan a notes app with editing and search", get no guide text.

## Plan your project

Pick the **Plan** profile and describe what you want to build. The reply lists a goal, steps in priority order with how to tell each is done, and blockers. Ask for changes until it looks right, then click **Save as Project Plan** under the reply. Pre writes it to `.pre/plan.md`; if a different plan is already saved, it asks before replacing it, and steps with the same title keep their status.

A saved plan appears as **Plan** near the top of the sidebar, with the next step under it, so you can see where you left off after reopening the project. Open it to see the goal, every step and the blockers:

- Click a step's circle to mark it done, or click again to undo.
- Click **Start in Chat** to open a chat with that step, how to tell it's done, and the goal in the message field. Pick a profile and press Return to send. The step shows as **Started**.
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

Chats in a folder are saved in its `.pre/chats/` folder, one file per chat, so active and past chats come back with their transcripts when you reopen the folder. A reply that was still running when Pre quit comes back stopped, with the note “Stopped when Pre quit.” Removing a past chat deletes its file. Pre saves a chat once you send a message or pin context.

Choose a terminal or build from the chat composer’s **+** menu, or right-click its sidebar entry and choose **Add to Chat**. The attachment captures the latest 12,000 characters of output at that moment. Expand **Terminal History** to choose a saved session by folder, closing time, and command when available.
