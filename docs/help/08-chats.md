# Chats

Ask a question about your code, or about how Pre works, without leaving the window. Each chat is an entry in the sidebar.

## Chat on iPad

In a project, tap **⋯ → New Chat** or press **⌘K**. If the project has no host, tap **Choose Host**. This sets **Run On** for tasks, terminals and new chats. After its first message, a chat stays on that host and branch. The chat’s header [names the host](#chat-on-a-host).

New chats use the agent, model and permission level in **Settings → Agents**. The capsule beside the message field shows an icon for the permission level, then the model. Tap it to choose an agent or model, or pick a tab under **Thinking effort** (when available) and **Permissions**. Use **Configure Models…** at the end of the model list to show or hide models.

To switch accounts, choose a [host profile](#remote-host-profiles) under **Settings → Agents → Profiles**. The choice applies to the project on that host, and changing accounts starts a new session with recent chat history. When the profile isn't the default, its name appears beside the model button; tap it to open those settings.

Press Return to send your message, or Shift-Return on a hardware keyboard to start a new line. Touch and hold a message or reply to select part of its text and copy it. In a table, touch and hold a cell to copy the whole cell.

Files, diffs, tasks and other panes open beside the chat appear as dashed pills. Tap one to attach its current contents. Select text in an editor, terminal or task output first to attach only that. Tap **+** beside the message field for everything in [the context picker](#which-chat-receives-it), or touch and hold any sidebar entry and choose **Add to Context**. Tap **×** on a pill to remove it. To attach something from an earlier message, touch and hold its pill and choose **Use Again**.

Each attachment records [where it came from](#where-a-snapshot-came-from). Touch and hold its pill to see that.

To send an image, copy it, then press **⌘V** in the message field, or touch and hold the field and choose **Paste**. See [Images](#images).

To attach a [skill](#skills), tap **+** and choose it, or type `/` at the start of a message or a new line and tap a match. With a hardware keyboard, use ↑ or ↓ to move the highlight, Tab or Return to attach and Escape to dismiss the list. On iPad, Pre offers its bundled skills, the project's own, and those [installed on the host](#skills-installed-for-a-cli) for the chat's agent.

Send another message during a reply to add it to the reply (Codex and Antigravity) or queue it (Claude Code). Use **Allow** or **Deny** when asked, or **Stop** to interrupt the reply. A second editing chat waits for the first unless you choose **Send Now**.

When a reply changes files, a **Changed N files** card appears below it. Tap a file to open its diff as a popup, or in a blank or provisional pane in a split layout. Touch and hold for **Open as Popup**, **Open in Pane**, **Open to the Right**, **Open File** or **Revert File…**. **Open File**, also above the diff, opens your local file when it's the same, or the host's version; it isn't offered once the host is removed from Settings. **Stack Previous** [merges the card before this one into it](#review-a-runs-changes). Tap **Changes** to [review and commit the host’s current edits](05-git.md#changes-on-a-host). **Reviewed** clears the review badge in the sidebar, as does committing there in Pre.

Tap **Review** on the card to open a Plan chat on the same host and branch with the changes attached, ready to send. Tap the arrow beside it to pick another model. Turn on **Auto-send back to this chat** there to run the review on the card and send its findings to the chat when it finishes; **Auto-approve commands** lets that review run commands without asking. The review runs on the host, so it goes on if you leave Pre, and its findings are sent when you open the project again.

Tap a file link in a reply to open the file. If the host's version may differ from yours, or the file isn't in the project, you see [the host's version](05-git.md#files-on-a-host), read only. Tap **Copy** above a code block or table to copy it. If you scroll up during a reply, the chat stays where you are; tap the down arrow to return to the latest message. The usage badge in the pane header shows the account’s limits and updates automatically when a chat opens, after a reply finishes, or when you tap **Refresh**.

When you leave the project window or move Pre to the background, Pre saves unsent text and images from every workspace in that window on this iPad. If you reopen the project or iPadOS relaunches Pre, messages still connecting and queued follow-ups appear before any text you were typing. Review the draft and tap **Send** when ready.

Tap a chat in the sidebar to reopen it, drag it into a pane or touch and hold to peek. Choose **Finish Chat** from the sidebar menu to move it to past chats and leave it open, or **Close Chat** (or close its pane with **×** or **⌘W**) to also take it out of the main area. Minimize the pane (**−**) to keep the chat active. Pre asks first if a reply is running. A chat with nothing in it disappears when you dismiss its popup, or minimize or close its pane. Saved messages remain readable offline. Pre reconnects to a running reply when you return.

## Start a chat on Mac

In a chat popup, **New Chat** replaces the current chat in place. Starting a chat from another kind of popup opens it on top. Press ⌘W to return to the source.

Click **Chat** in the sidebar, or choose **Workspace → New Chat** (⌘K). If a file is open, the chat opens beside it. You can also:

- Type **New Chat with** in the unified input box (⌘L) to start a chat with a specific agent or model, for example **New Chat with Claude Opus 5.5** or **New Chat with Codex GPT-6.2-Sol**. **New Chat with Codex Default** selects the CLI default when that option is visible in the picker. A provider command such as **New Chat with Claude** reuses your last model and effort for that agent. Starting a chat, sending a message, or changing its model or effort updates that choice.
- Right-click a file in the sidebar and choose **New Chat with File**.
- Right-click in the editor and choose **New Chat with Selection**.
- Type a question in the unified input box (⌘L) and choose **Ask in New Chat**. With the on-device model on, press Tab to get a suggestion; it can send the question to an active chat you name (see On-device intelligence).
- Click **Ask in Chat** (the speech bubbles) in the Find in Files header or in Problems, or press ⌘K while one of them is focused. The chat gets the search and its matched lines, or every problem with its file and line, errors first. Very long lists are cut off, and the attachment says how many files or problems it left out.

Press Esc in the message field to release keyboard focus and keep your draft. Click the field to resume typing.

## Add context to a draft

Other panes and popups open in your window appear as suggested pills above the message field, with a light fill and dashed outline. Suggested pills are not sent until you click them. Click a dashed pill to include it in the chat (it turns solid and pins its current snapshot for this chat); click it again or click **×** to exclude it.

Open editors contribute their selection or current file text, including unsaved edits and untitled buffers; files open in a Git diff or comparison view contribute that diff, and image previews contribute the image. Find, Problems, Plan, terminals and builds contribute their current results, output, or configured task definition (before a first run). Select text in a terminal or build to include just that text instead; its pill shows the terminal's or build's name and a short preview, such as `zsh · “swift build…”`. Selecting different text in the same file adds a new suggestion alongside a pinned excerpt.

Git and workspace panes also contribute structured snapshots when attached:

- **Changes**, **Commits**, and **Diffs** (staged, unstaged, untracked, conflicts, and branch diffs) contribute metadata, changed files or stats, and a shortened Git diff. **Changes** captures saved uncommitted changes when you attach it (remove and attach it again to refresh); omitted paths and diff limits are noted in the attachment, untracked files are listed without their contents, and before the first commit only staged changes have a diff. A commit gives its author, date and message, up to 30 changed files with their status (A, M, D, or R with the old name for a rename), and a shortened diff against its first parent. An individual untracked file diff includes its text (up to the diff limit); binary files have no text diff.
- **Folders** (main, reference, and opened folders) contribute their path and top-level directory listing.
- **GitHub**, **Worktrees**, **Chats**, **Tasks Configuration**, **Pre Help**, **History**, **Settings**, and **Home** contribute a bounded snapshot of their current state (such as repository/PR/checks/comments, worktree branches, recent messages, configured tasks, active help topic, recent history, non-default settings, or workspace folders).

When you press ⌘K with text selected in an editor, terminal, or build—or while Find or Problems is focused—that selection or list starts included (solid) for your first message. Manually added context starts pinned (solid with a pin icon), including items chosen through **+**, **New Chat with File**, **New Chat with Selection**, **Add to Context**, **Add to Chat**, and **Use Again**. Click a pinned manual item to keep it for the next message only.

Right-click a sidebar entry—or an entry in the History or Changes pane—and choose **Add to Context** to pin its current snapshot. This also works when the entry is closed. See [Which chat receives it](#which-chat-receives-it).

Right-click in an editor, on a Find match, or on a Problems row and choose **Add to Chat**.

### Where a snapshot came from

An attached file, selection, diff, output or result says where it was captured and when: this device or the host, the branch and commit, and any uncommitted or unsaved edits, such as `iPad · branch main at 1a2b3c4 · unsaved edits`. The agent gets this line too, because its own copy may differ. On Mac, point at the pill to see it. Changes on a host are attached from the host; **Changes** lists their files without contents, so open one to attach its diff, or its text from **Remote File**. A diff from a reply's **Changed files** names the chat and where it works. Attaching a file again replaces the earlier copy.

### Which chat receives it

**Add to Chat**, **Add to Context** and **Add Hunk to Context** pin the item to the chat shown in a pane or popup. If several chats are shown, choose one. If no chat is shown, Pre never picks one behind the scenes: choose one of your chats or **New Chat**. With no chats at all, Pre opens a new draft.

Click **+** beside the message field to attach a skill, the last editor selection, current Find results, current Problems, uncommitted Git changes (the changed files and a shortened diff), a terminal or build, or a workspace file. Type part of a name or path to narrow the list; skills whose names match come first, and descriptions are searched only when no name matches. Typing or pasting a file's exact path shows it at once, before the folder scan finishes. The path can be relative to the folder, or absolute (`/…` or `~/…`) for any file on your Mac, including one outside the workspace. Choosing a text file captures its current text, including unsaved editor changes; choosing an image file attaches the image. Any other file, such as a PDF, is attached by its path, and the agent opens it with its own tools. The agent always sees an attached file's workspace path, so when a long file is cut off it can read the rest.

## Pasting formatted text

Press **⌘V** in the message field to paste text copied from a web page or document as Markdown, so the agent gets its links, lists and code. **Edit › Paste** and **Paste and Match Style** (**⌥⇧⌘V**) paste plain text.

## Images

Attach an image file from **+**, an open image pane's suggested pill, **Add to Context** / **Add to Chat**, or **New Chat with File**, or copy a screenshot or image (or image files in Finder) and press ⌘V in the message field. Each image becomes a pill with a thumbnail; click **×** to remove it, or click the pill to pin it for later messages. You can send an image with or without text. The sent message shows the images above your text; click one to open it.

Pre saves attached images in `.pre/chats/images/`, downscaled to at most 2000 pixels on the longest side, and deletes them when you remove the chat. Claude Code, Codex and Antigravity receive the image itself. When text is also on the clipboard, ⌘V pastes the text. On Mac, the Edit › Paste menu item pastes text only.

In a [chat on a host](#chat-on-a-host), Pre sends the images to the host with your message. On iPad, touch and hold a pill and choose **Pin to This Chat** to keep the image for later messages. Tap a sent image to view it, or touch and hold it and choose **Use Again**.

## Send, follow up and stop

Press Return to send. While a reply is streaming, anything you send is queued and goes out when the reply finishes. Antigravity and Codex are the exceptions: they take the message into the running reply (see below), unless you change permissions or skills mid-reply, in which case the message queues with the permission and skills selected when you pressed Return. Later changes apply to later messages. Press Stop (⌘.) to end a reply early. The partial reply stays, and any queued messages return to the message field.

## Chat on a host

A new chat runs where **Run On** points in the [location button's menu](04-terminal-and-tasks.md#choose-where-work-runs): this Mac or a host. On a host, the agent uses the [workspace checkout](10-execution-hosts.md#workspace-checkouts). After the first message the chat keeps its host. If you switch branches in the workspace, the next turn of an ordinary chat follows the workspace and shows a branch change notice.

The chat's header names the host. When another branch is checked out here, it also names the chat's branch, such as **nuc · topic**; click or tap it to switch to that branch. To hide it, choose **Customize Header…** from the header’s menu and turn off **Chat Location**.

The agent uses the CLI installed on the host and that CLI's own sign-in, or the [host profile](#remote-host-profiles) you chose for the project. Before every message Pre sends the branch's new commits. Your uncommitted edits aren't sent, so if you have any, [Pre asks](10-execution-hosts.md#choices-before-a-run) whether to commit them first. If you cancel, the message goes back to the message field.

- **If the agent isn't installed.** An empty chat says when the host doesn't have its CLI. Install it in a [terminal there](04-terminal-and-tasks.md#terminals-on-a-host), then click **Check Again**, or choose another agent. **Host Settings…** opens **Settings → Hosts**, where [**Tools**](10-execution-hosts.md#connect-to-a-host) lists what each host has.
- **While you're away.** Replies keep running if the connection drops or you quit Pre. When you're back, the chat catches up and shows any approval or question still waiting. Pre never answers one for you or sends a message twice. A message that didn't reach the host goes back to the message field.
- **Follow-ups on Mac and iPad.** If you change the account, permission level or effective Codex sandbox during a reply, your next message waits for a new turn. If you leave before the host confirms a follow-up, Pre puts it back in the message field when you return. Check the reply before sending it again.
- **Stopping a reply.** If the host can’t confirm Stop, the chat stays active. Reconnect and try Stop again before closing it.
- **The agent's edits** stay on the host until you commit them. A **Changed N files** card below the reply shows what that reply changed; click a file to open its diff as a popup, or in a blank or provisional pane in a split layout (**⌥-click** for a pane, **⌘-click** for a split to the right). Right-click for the same choices. **Changes** opens [Working Changes](05-git.md#changes-on-a-host) with the chat's branch, to review and commit there. It includes edits from other runs too. Neither it nor **Open File** is offered once the host is removed from Settings. **Revert…** and **Revert File…** [put files back on the host](#revert-a-runs-changes). **Commit…** is for chats on this Mac. Changed files the host doesn’t send, such as binary files and files over 1 MB, are listed with the reason instead of a diff, and can’t be reverted from the card. **Changes unavailable** means Pre couldn’t get the reply’s changes; use **Changes** to see the current edits on the host.
- **The agent's commits** come to your branch before the next run there, or when you choose [**Bring Commits Here**](05-git.md#commits-made-in-a-terminal-or-by-an-agent).
- **File links** open your local file when it's the same, or the host's version, read only. See [Files on a host](05-git.md#files-on-a-host).
- **Conflicts.** When a merge on a host finds conflicts, [**Resolve with Chat**](05-git.md#resolve-conflicts-with-a-chat) opens a chat there for you.

### Claude Code and Antigravity on a Mac host

Claude Code and Antigravity keep their sign-in in that Mac's Keychain, which is locked for remote connections. A chat can fail to sign in there even though the CLI works at that Mac. Codex keeps its sign-in in a file, so it isn't affected.

1. Click **Open Terminal** in the chat, or open any terminal on that host in Pre. Unlocking from another SSH app doesn't help.
2. Run this and enter that Mac's login password:

   ```sh
   security unlock-keychain ~/Library/Keychains/login.keychain-db
   ```

3. If you've never signed in there, or it still fails, also run `claude auth login` or `agy acp --login`.
4. Send your message again.

You may need to unlock it again after that Mac or Pre Server restarts, or when the Keychain locks itself.

### If the host is gone

If you remove the host, or it's no longer available, the chat stays readable and says why it can't continue. Start a new chat to go on.

## Voice mode

Click the **waveform** button beside the send button (or choose **Workspace → Toggle Voice Mode**, ⌥⌘V) to start a continuous hands-free voice loop on that chat pane. Pre pins the bundled `voice` skill for the session, transcribes your speech on-device, sends each utterance after a short pause (or click **Send** to send right away), and speaks the reply aloud before resuming listening. Click the **microphone** button in the voice bar (or choose **Workspace → Mute Voice Microphone**, ⌥⌘M) to mute or unmute the microphone without ending the session.

- **Spoken summaries:** With the `voice` skill active, the agent keeps its full written response in the chat and includes a concise spoken summary that Pre reads aloud directly. When a long or code-heavy reply has no spoken summary, Pre uses the on-device Apple Foundation Model (or strips code and Markdown if the model is unavailable).
- **Voice commands:** While a turn is running, say **stop** or **cancel** to interrupt it. When an approval prompt appears, Pre reads it aloud and accepts **allow**, **allow for session**, or **deny**. A command too long to read aloud must be allowed by clicking. When an agent asks a question (multiple choice or free text), Pre reads the question and options aloud and accepts an option number, option name, spoken answer, or **cancel**. Say **exit voice mode** or **stop listening** (or click **×**) to end the session.
- **Interrupt speech (barge-in):** Start talking at any time while Pre is speaking (or click **Skip** in the voice bar) to stop playback immediately and continue listening. If you’re already talking when Pre has something to say, it waits until your message is sent.

Voice mode uses Apple's on-device Speech recognition and asks for Microphone and Speech Recognition permission the first time you start it. Under **Settings → Agents → Voice Mode**, you can turn **Enable Voice Mode** on or off and configure the spoken **Voice**, **Speaking Rate**, and **Silence Before Sending** delay.

Replies written in Markdown are formatted: headings, bulleted and numbered lists, quotes, tables and dividers appear as they would in a document, and tables and code blocks have a **Copy** button. A code block whose fence names a language the editor knows, such as `swift` or `py`, is colored with the editor theme. A reply without Markdown structure keeps its line breaks as written. Drag across paragraphs, headings, list items and equations to select them together and copy them; each equation copies as its LaTeX between `$$…$$`. Links, bold, italic, code and lists are kept when you paste into apps such as Pages, Mail or Notes, without Pre's colors. Right-click a reply and choose **Copy Reply as Markdown** to copy its whole source. Tables and code blocks are selected separately; drag across cells or rows in a table (or click **Copy** / right-click **Copy Table**) to copy as Markdown, HTML, and rich text. Long table cells wrap onto multiple lines; scroll horizontally to see columns that extend beyond the chat.

Math written in LaTeX is formatted. An equation on its own lines, between `$$…$$` or `\[…\]`, is typeset with KaTeX and centred: stacked fractions and limits, matrices, `aligned`, `cases` and most other LaTeX math. An equation wider than the chat is scaled down to fit. If KaTeX can't read an equation, it's shown as text the same way as inline math.

Inline math, between `$…$` or `\(…\)`, flows with the sentence as text: variables are italic, `x^2` and `x_i` become superscripts and subscripts, and symbols such as `\alpha` or `\le` become α and ≤. Fractions and roots are written flat, like `(a + b)/2`, and an inline matrix appears as its source. A dollar amount such as "$5 and $10" stays as text.

Right-click an equation and choose **Copy LaTeX** to copy its source.

Click a file link in a reply, such as `Sources/App.swift:42`, to open the file in Pre at that line. Paths are relative to the workspace folder; web links open in your browser.

## Move around a long chat

| Navigation | How |
| --- | --- |
| Follow / jump to bottom | Scroll to the end or click the floating **↓** button (blue dot = new messages, orange dot = waiting for your approval or answer) |
| Previous / Next prompt | `⌥⌘↑` / `⌥⌘↓` (**Go** menu; works even while typing in the message field) |
| Chat Outline | Click the list icon in the chat header to jump to unresolved approvals, questions, proposals, change cards, or prompts (a dot marks unresolved items) |
| Find in chat | `⌘F` (next `⌘G` / `Return`, previous `⇧⌘G` / `⇧Return`; unfolds matching tool calls) |
| Expand or collapse activity | Click or tap the summary to see tool calls, edits, approval requests and decisions. Pending prompts, failures and stops stay visible. |

While you’re at the bottom of a chat, new output keeps it scrolled to the end; scroll up to read and the view stays put while the reply streams. Click or drag to select visible reply text without losing your place. Sending a message returns to the bottom, and switching away and back restores your scroll position.

Press **⌘F** in a chat to use the same find bar as the editor (**Match Case**, **Match Whole Word**, **Use Regular Expression**, match count). Press **Esc** or click **×** to close it. On the Mac, text in code blocks isn’t highlighted.

## Permissions, skills and providers

Tap the capsule beside the message field to choose a **Claude Code**, **Codex**, or **Antigravity** model. Pick a tab under **Permissions** to change the level: **Edits** is Accept Edits and **Full** is Full Access. Use the **i** button to compare what each level allows for that agent. Selecting a different level clears session approvals and applies to the next message. Choose **Allow Full Access** to confirm Full Access, or **Cancel** to keep your current level.

| Permission | Runs without asking | Asks for approval |
| --- | --- | --- |
| **Plan** | File reads & inspection commands (`git diff`, `ls`) | File edits and all other commands, including Git stash exports with `--output` (for planning/review; clicking **Allow** still runs them) |
| **Ask** | File reads | File edits and shell commands |
| **Accept Edits** | File edits (plus in-sandbox commands on Codex) | Shell commands (outside sandbox on Codex) |
| **Auto** | Provider-assessed safe actions (or Codex Sandbox policy) | Irreversible actions (or outside sandbox) |
| **Full Access** | File edits and commands with no sandbox | Nothing (Claude deny rules still apply; use only in restorable folders) |

When the agent asks for approval, the chat shows **Allow**, **Deny** and **Allow for Session**. For commands, **Allow for Session** allows all subsequent commands in that chat until you change its permission level or Pre quits. For edits and other tools, it uses the provider's own session grant when offered, or otherwise allows matching requests for the same tool in that chat until you change permissions or Pre quits.

When an agent asks you a question (multiple choice, checkboxes, or free text), the chat shows a question card and the sidebar row shows a needs-you badge. Choose one or more options or type your own answer and click **Submit**, or click **Cancel** to dismiss it without answering. This works across Claude Code, Codex, and Antigravity, including at the **Plan** permission level.

In the model picker, scroll to the end of the model list and choose **Configure Models…**. Scroll through **Model visibility** and use the switch beside each Claude Code or Codex model to show or hide it across chats. **Done** stays available above the list and returns you to the picker. Hiding a model preserves the choice in chats already using it. When a vendor catalog refreshes, new models appear automatically.

Click the info button beside **Thinking effort** to see what each level does. Turn off a level's switch to remove its tab from all of that agent's chats. A chat already using a hidden level keeps the tab until you pick another one. **Default** always stays. When there are more tabs than fit, scroll the row sideways.

Permissions are enforced per provider:

- **Claude Code** runs **Plan** in plan mode with edit tools turned off; inspection commands run automatically and other commands ask for your approval. **Ask** uses manual approval mode, **Accept Edits** uses accept-edits mode, and **Auto** uses auto mode.
- **Codex** runs **Plan** in the `read-only` sandbox with `on-request` approvals (so commands inside the sandbox run without asking, while edits or actions outside the sandbox ask for your approval). Writable levels use **Settings → Agents → Codex Sandbox** (default `workspace-write`) with `untrusted` (**Ask**), `on-request` (**Accept Edits**, so commands inside the sandbox run without asking), or `never` (**Auto**).
- **Antigravity** runs **Plan** only after confirming Plan mode; reading, searching, thinking and inspection commands run automatically while other commands or edits ask for your approval. Writable levels set Antigravity's `default` (**Ask**), `accept-edits` (**Accept Edits**), or `auto` (**Auto**) mode.

You can change permissions on any message. You can change the provider only before the first message, because the chat keeps that provider's session. A new chat starts with **Settings → Agents → Default Provider**, **Default Model** and **Default Permission** (`Claude Code`, the CLI's default model and `Ask` by default). Default Model lists every model the chosen provider's CLI last reported and sets that provider's model setting, so switching the provider shows its own model. **Claude Model**, **Codex Model** and **Antigravity Model** in each provider's section are the same kind of picker, so you never need to type a model ID. If Pre can’t find the CLI, the chat shows which tool to install and links to its binary setting.

### Skills

Reusable instructions live as standard **skills** (`SKILL.md` files with `name` and `description` YAML frontmatter). Pre loads skills from:

- Bundled skills (such as `plan`) inside `Pre.app`
- `~/Library/Application Support/Pre/skills/<name>/SKILL.md` for global skills
- `.agents/skills/<name>/SKILL.md` for shared project skills (overrides global and bundled skills)
- `.pre/skills/<name>/SKILL.md` for personal workspace skills (kept out of Git by default; highest priority, overriding `.agents/skills/`)

```markdown
---
name: reviewer
description: Review code changes for bugs and regressions.
---

Point out bugs and edge cases before style notes.
```

Type `/` at the start of a message or a new line to browse available skills. Keep typing to filter: names that start with what you typed come first, then names containing it, and descriptions are searched only when no name matches. The first match is highlighted. Use ↑ or ↓ to move the highlight, then press Tab or Return to attach that skill. You can also click a match. Typing a full name followed by Space (for example, `/plan `) attaches that skill. Press Escape to dismiss the matches and keep the slash text in your message. You can also choose a skill from **+** beside the message field. Attached skills appear as pills above the message field. Click a pill’s **×** to remove it for later messages. Claude Code receives host skill folders via `--plugin-dir` alongside attached skill instructions. Codex receives host skill roots on startup and attaches file-backed skills natively on each turn. Antigravity receives attached skill text in the prompt.

#### Skills installed for a CLI

Each CLI's own skills appear too, but only in chats with that provider, because no other CLI can load them:

- **Claude Code**: `~/.claude/skills/`, the workspace's `.claude/skills/`, and the skills of every plugin turned on in Claude Code's `enabledPlugins` settings. Plugin skills are named `plugin:skill`, for example `/mattpocock-skills:tdd`.
- **Codex**: the skills Codex itself reports, including those of its enabled plugins. Pre asks Codex for them the first time you show a Codex chat in a window.

Attaching one of these tells the agent to use that skill by name, and the CLI loads it with its own files. If you switch a chat to a model from another provider, a skill only the old provider can load stays as a dimmed, struck-through pill and isn't sent; switch back to use it again. Antigravity chats offer only Pre's skills.

A [chat on a host](#chat-on-a-host) offers the skills installed on that host instead, for the host profile you chose. The project's own `.claude/skills/` appear after the chat's first message. If the host doesn't have an attached skill when you send, the message goes without it and the chat says so. The skill stays pinned, so Pre checks again on the next turn.

On the Mac, open **Settings → Agents → Skills** to view this Mac's loaded skills with their source (`Bundled`, `Global`, `.agents`, `.pre`, `Claude Code` or `Codex`, plus the plugin name), open any non-bundled `SKILL.md` in Pre, reload after editing, or open the Global, `.agents/skills`, or `.pre/skills` folder in Pre. Changes to global skills load automatically and apply from your next message.

## Claude Code

Pick a Claude model from the model button to chat with Claude Code. It runs in the window's main folder with your own Claude settings and can read the reference folders. Before the first message, the chat says what it may do based on the selected permission level. When Claude wants to do something that needs your approval, such as running a command, the chat shows what it wants to do with **Allow**, **Deny**, and **Allow for Session**. The sidebar row shows a needs-you badge, and the reply waits for your answer. To decline everything that would ask instead, turn off **Settings → Agents → Claude Interactive Approvals**. Follow-ups continue the same Claude session, also after Pre restarts. Each Claude chat keeps its own Claude process so follow-ups start without relaunching. Idle Claude chat processes stop after **Settings → Agents → Claude Idle Timeout** (15 minutes by default; set to Off to keep them running until the chat or window closes), and resume automatically on your next message. Pre also stops them when you finish the chat, close the window, or quit. Stop interrupts that chat's reply and keeps its process, so your next message goes out as soon as Claude has stopped. If Claude doesn't stop within a few seconds, Pre ends the process, and your next message starts a new one that picks up the conversation. Changing the thinking effort, or switching to or from Plan or Full Access, also starts a new process that picks up the conversation. **Allow for Session** appears for edit approvals when Claude proposes switching this session to Accept Edits; later edits in the session then go ahead without asking.

### Background commands

When Claude starts a command in the background and ends its reply, the chat looks finished, but Claude reports back by itself when the command is done. The report appears as a new reply in the same chat, with the usual approvals, **Stop** and unread dot. You can keep chatting meanwhile. While it runs, the chat's header shows a clock with the number of tasks (click it to list them), its sidebar row shows a clock, **Live Activity** includes it, and the idle timeout waits. Finishing the chat, closing the window or quitting ends the work, so Pre asks first. You can change the model, or switch between Ask, Accept Edits and Auto, without ending it. Other changes, such as effort, Plan or Full Access, restart Claude, so Pre asks when you send.

### Model and thinking effort

The model button shows the model the next message uses, such as **Fable 5.2**, or **Claude** for Claude Code's default, after an icon for the permission level. On the Mac, point at the button to see the level's name. Click it to pick a model and a **Thinking effort** tab. The list comes from your Claude Code install. It updates when Claude starts, and when you open a Claude chat or the model picker after updating Claude Code. Until Claude first reports its models, it shows Claude's short names (Opus, Sonnet, Fable, Haiku). **Default** leaves the choice to Claude Code. A change applies from the next message, also in the middle of a chat, and is saved with the chat.

A new chat starts with **Settings → Agents → Claude Model** and **Claude Reasoning Effort** when set.

If Claude Code isn't signed in, the chat shows **Sign In…**. It runs `claude auth login` in a terminal; send your message again when that finishes. If Pre can't find `claude`, install Claude Code or set **Settings → Agents → Claude Binary**.

When you ask how Pre works (for example "How do I configure a build task?"), the matching section of Pre Help is passed along, and the message shows a **Help** pill naming it. Requests about your own project, such as "Plan a notes app with editing and search", get no help text.

## Plan your project

Open **Plan** from the sidebar (or **Workspace → Plan → Show Plan**) to manage your workspace’s goal, steps, blockers, linked Markdown docs, decisions, open questions, and handoff log (see **Plan** in Pre Help).

Claude Code, Codex and Antigravity chats can read the plan and propose changes, which you accept or reject one at a time (see **Changes proposed by agents** under **Plan**). Chats connect to your plan in three ways:

- **Draft with Agent** — from an empty Plan pane (or **Workspace → Plan → Draft Plan with Agent**), opens a Plan chat with the `plan` skill pinned so you can shape a plan together and attach existing Markdown notes with **+**.
- **Start in Chat** — from a step in the Plan pane (or **Workspace → Plan → Start Step in Chat**), opens a CLI-agent chat linked to that step with a short prompt naming the step’s ID and title (the agent reads the full step and current state via `pre-mcp`). Pick your permission level and press Return to send. Linked chats appear in the step’s detail view. Use the arrow beside **Start in Chat** to choose a model for this chat. Clicking the button itself uses your default chat settings.

  After a reply, click **Mark Step … Done…** to mark the step done locally, even if no files changed. The sheet drafts an optional log entry from the last reply. Edit it (expand **Changed files** if available) or clear it to skip the entry. Click **Mark Done** to save immediately without using tokens. Press ⌘Z in the Plan pane to undo both together. To have the agent check the step first, use the arrow and choose **Ask Agent to Check and Propose…**. This sends a message asking the agent to propose both changes or explain what remains. Control-click the sent message in the transcript and choose **Show Original Prompt** to inspect the exact instruction sent to the agent.

- **Revise in Chat** — from the Plan pane’s overflow menu (or **Workspace → Plan → Revise Plan in Chat**), opens a Plan chat with the `plan` skill and a summary of the plan attached. It stays at Plan if you switch to another model.

## Review a run's changes

When an agent that can edit files answers a message, Pre notes the workspace's files before the message goes out and compares them when the reply ends, stops or fails. A **Changed N files** card then appears below the reply. It lists each created (A), modified (M) or deleted (D) file with its added and removed line counts. This works in any folder, with or without Git. Edits you made before sending aren't counted as the agent's.

- For a local run, click a file to open its diff against the version from before the message as a popup (**⌥-click** for a pane, **⌘-click** for a split to the right). Use the **‹** / **›** buttons in the diff header to step through the run's other changed files. When stepping from a pane, Pre focuses the destination diff if it’s already open in another pane.
- Press **⌘F** to search the current file’s diff in either layout. Use **⌘G** and **⇧⌘G** to move between matches across hunks.
- **Open in Context** (or **Open File**) opens the file at that change. Press **Go Back** (⌃⌘←) to return to where you were editing.
- **observed during this run** marks a change the agent didn't report as an edit, such as a file written by a shell command or a build, or one you saved yourself while it ran.
- When two chats run at once, a file another chat's agent reported editing stays on that chat's card. A Plan or Ask chat in which you allowed nothing also leaves out changes its agent didn't report if they're on the card of another chat that could edit files. If both chats could edit, such a change appears on both cards as **observed during this run**.
- **Review** opens a Plan chat with this run’s changed files, diffs and the agent’s last reply attached (so the reviewer can answer the agent’s stated decisions rather than repeat them), ready to send for code review. Pre remembers your last two review models and preselects the most recent one that differs from the current chat’s model; until a different review model is saved, clicking **Review** opens the model menu so you can pick one. Use the arrow on the right to start a review with another model (and save it for next time)—including the current chat’s model if you want to review with it—and (in an active chat) toggle **Auto-send back to this chat** to run the Plan review inline on the card right away and automatically send its findings back to the current chat instead. Turn on **Auto-approve commands** as well to let that inline review run the commands it asks about (for example, a build or test outside the read-only sandbox) without waiting for Allow or Deny on the card. File edits and other tools still ask. An approved command can still write files as a side effect. When the chat’s agent disagrees with a finding, it asks you with a question card instead of deciding itself. Control-click the sent review message in the transcript and choose **Show Original Prompt** to inspect the exact instruction sent to the agent.
- For a chat on a host, **Review** works on that host and branch and offers the models set up there, so the reviewer can read the changed files. An inline review goes on there if you close the window or quit Pre, and its findings are sent when you open the project again. If Pre can’t follow it, the card says why and offers **Retry**.
- **Commit…** (on the latest card in a Git workspace with uncommitted changes) opens an inline commit popover with the pre-drafted commit message, scope controls, and **Open Changes** if you want to stage individual files or hunks first.
- **Stack Previous** merges the card before this one into it, for example a fix run after a review. Each file then shows one diff from before the earlier run to after this one, and Review, Revert and Reviewed cover both runs. **Review** attaches the agent’s final reply from each stacked run, oldest first. Click it again to stack more runs. If a file both runs changed was edited between them (by you or another chat), was reverted on either card or has a diff on only one of them, Pre doesn't stack them and says which file, because reverting the stack would undo the wrong edits; review those runs separately. Stacking can't be undone, and it drops the cards' inline reviews.
- **Reviewed** marks that run's changes as reviewed without changing any files. The review badge in the sidebar clears once every run has been reviewed. Committing a run's changed files in Pre also marks it reviewed once none of its unreverted files have uncommitted changes left (for a chat on a host, committing its branch's files there in Pre marks its runs reviewed).

Files the agent changes update in open editors as it works, as with any change on disk. An editor without unsaved edits shows the new text right away, and ⌘Z brings back what it showed before. An editor with unsaved edits keeps them and shows a banner: **Use Disk Version** takes the agent's version (⌘Z brings yours back), and **Keep Mine** keeps your text and saves the agent's version in Pre's Recovered folder. Until you review a run, unreverted files the agent reported editing rank higher among the sidebar's recent entries.

Pre leaves out `.git`, `.pre` and anything your `.gitignore` files ignore. Direct reviews include local files such as `.env.example`. Binary files, files over 1 MB and files beyond the 64 MB text budget for each version are listed without a diff. In plain folders and workspaces with nested repositories or submodules, Pre checks up to 20,000 files, including files inside those repositories. Git LFS pointers are listed without a diff and can’t be reverted. Cards are saved with the chat, so after Pre restarts each card is still there with its diffs, reverted files and reviewed state.

If the card says **Changes unavailable**, Pre couldn’t compare the workspace after the turn. Check your files before continuing.

## One editing chat at a time

Only one chat at a time edits a folder without asking (Accept Edits, Auto or Full Access), so two agents don't change the same files at once and each run's card stays its own. If you send such a message while another chat is doing that, the message waits instead: the chat shows **Waiting for “…” to finish editing this workspace** and its sidebar row says **Waiting to edit**. It sends by itself when the other reply ends or is stopped. Messages you send meanwhile go after it.

- **Send Now** sends it right away anyway.
- **Cancel** stops waiting and puts the message back in the message field.
- If you finish or close a chat while it’s waiting, it moves to past chats with the queued messages back in the message field. Send them before quitting Pre or deleting the past chat.

Chats on this Mac and on each branch on a host use different folders, so they don't wait for each other. Plan and Ask chats never wait, because they ask before each edit. While the first message waits, its provider is locked. Cancel it to choose another provider. In a step-linked chat, Mark Step Done becomes available after queued work finishes. On Mac, a waiting message isn’t kept if Pre quits.

## Revert a run's changes

Click **Revert…** on a card to put every file it changed back to its version from before the message. To revert one file, open its diff popup and click **Revert File…**, or right-click the file on the card. A sheet says what will happen to each file before anything changes:

- A file still as the run left it gets its earlier version back. A file the run created is removed, and one it deleted is recreated.
- If you edited the file after the run, your edits are kept and only the run's changes are undone.
- If you edited the same lines the run changed (or lines right next to them), the sheet shows each overlap with your version, the agent's and the one from before the run. Choose **Keep Yours** or **Use Before Run** for each.

For a chat on a host, Pre reverts the files in its branch's worktree there, and the sheet shows overlaps with whatever is on the host now. Files on your device don't change, including commits that already came here. If a file changes again before you confirm, or a reply is editing files there, Pre leaves it alone and says so in the chat. Files whose line endings Git converts on the host can't be reverted.

Reverted files are marked **Reverted** on the card, and the chat notes what was reverted. On this Mac, open editors update to show the reverted text, and ⌘Z in the editor brings the agent's version back. Save or discard unsaved edits in a file before reverting it.

Revert only restores file contents. It doesn't undo commands the agent ran, commits, installed packages, or changes outside the main folder, in `.git`, `.pre` or ignored files. Binary files and files over 1 MB can't be reverted, and a recreated file gets default permissions.

## Status in the sidebar

While no chat is active, the sidebar shows a pinned **Chat** entry, just like **Terminal**. Click it to start a chat, which takes its place near the top of the sidebar.

| Badge | Meaning |
| --- | --- |
| Spinner | Reply is currently running |
| Unread dot | A reply finished or failed while the chat wasn’t open (opening clears it; **⌥⌘U** opens the next one) |
| Eye | Run changed files you haven’t reviewed yet (click **Reviewed** or commit them in Pre to clear) |
| Warning | Last run failed or needs attention |

Swipe left on a chat, choose **Close** from its context menu, or close its pane with ⌘W or ×, to move it to past chats below the separator and close its pane or popup, like closing a terminal. **Finish Chat** in the context menu moves it to past chats and keeps it open where it is. Click − (Minimize to Sidebar) to put the pane away and keep the chat active. Its transcript stays readable. If a reply is still running, swiping shows **Stop** and closing the pane asks first; confirm to stop the reply and finish the chat. Swiping left on a past chat only hides it from the sidebar (**⌘Z** brings it back); its transcript is kept. To delete it, open its context menu in [History](01-workspaces.md#browse-history) and choose **Delete…**. A chat with nothing in it (no messages, pinned context or skills, linked plan step, typed draft, or attachments) is removed directly when you minimize, dismiss, close, or finish it, so it doesn't clutter the sidebar, past chats, or History.

To keep the active sidebar tidy automatically, set **Settings → Agents → Auto-Archive Minimized Chats** (`agent.autoArchiveMinimizedChats`, Off by default) to move idle minimized chats to past chats after **15 Minutes**, **30 Minutes**, **1 Hour**, **4 Hours**, or **24 Hours**. Pre skips chats that are open, pinned, running, unread, or have background work, unreviewed changes, waiting approvals, errors, or unsent drafts.

Swiping left on the **Chat** entry shows **Hide**. Choose **Workspace → New Chat** to get a chat again.

## Saved chats

Chats in a folder are saved in its `.pre/chats/` folder, one file per chat, so active and past chats come back with their transcripts when you reopen the folder. A reply that was still running on this Mac when Pre quit comes back stopped, with the note “Stopped when Pre quit.” One on a host carries on. Deleting a past chat from History deletes its file. Pre saves a chat once you send a message or pin context. If a saved CLI session is no longer available when you resume a chat, Pre starts a fresh session with your recent transcript automatically.

Choose a terminal or build from the chat composer’s **+** menu, or right-click its sidebar entry and choose **Add to Chat**. The attachment captures the latest 12,000 characters of output at that moment. Expand **Terminal History** to choose a saved session by folder, closing time, and command when available.

## Chat with Codex

Open a workspace folder, start a chat, and choose a model under **Codex** in the model picker. Codex runs in the window's main folder and can also read the window's reference folders. Pre reads the installed CLI’s local model catalog when you open the picker. Choose **Codex Default** to let the CLI select its model. If the catalog is missing, you can still use the default or set **Codex Model** and **Codex Reasoning Effort** in Settings. Use the **Thinking effort** tabs to choose a level supported by the selected model. Model and effort changes apply to the next message. **Plan** uses the read-only sandbox; writable permission levels use **Settings → Agents → Codex Sandbox** with the approval policy for the chosen level (**Ask** → `untrusted`, **Accept Edits** → `on-request`, **Auto** → `never`); **Full Access** always uses `danger-full-access` with `never`. Codex streams its reply, commands and edits as they arrive. When it asks before a command or edit, the chat shows **Allow**, **Deny**, and **Allow for Session**, and the reply waits for your answer. When Codex offers no way to decline and carry on, Deny also stops the reply. A message you send while Codex is replying (the message field says **Add to the reply**) joins the running turn, unless you changed permissions or skills mid-reply. Send a follow-up to continue the thread. Switching permissions keeps the same Codex thread and applies the new sandbox and approval policy on the next message. Click Stop to interrupt that chat's turn; other chats keep going.

All Codex chats in a window share one `codex app-server` process. It starts with the first message, restarts with the next message if it stops unexpectedly, and ends when you close the window or quit Pre (or after **Settings → Agents → Codex Idle Timeout** when enabled; Off by default).

Set **Codex Model** and **Codex Reasoning Effort** to choose defaults in Settings. If the chat shows **Sign In…**, click it to run the configured Codex binary’s login command in a terminal, then send your message again.

## Chat with Antigravity

Open a workspace folder, start a chat, and choose a model under **Antigravity** in the model picker. Pre runs the installed Antigravity CLI (`agy acp`) in the window’s main folder and passes the window’s reference folders via `--add-dir`. **Antigravity Default** uses the model chosen in Antigravity, or **Settings → Agents → Antigravity Model** and **Antigravity Reasoning Effort** when set. The picker lists your account’s models, such as Gemini Neon. The list updates when an Antigravity chat starts, and when you open an Antigravity chat or the model picker after updating the CLI. Windows whose profile has its own Antigravity folder update it only when a chat starts. The **Thinking effort** tabs offer the levels that model supports. Model and effort changes apply to the next message. Replies stream in as they’re written, and the chat lists each file Antigravity edits and each command it runs.

When Antigravity asks before an edit or a command, the chat shows **Allow**, **Deny**, and **Allow for Session**, and the reply waits for your answer. With **Plan**, Pre switches Antigravity to Plan mode, allows inspection commands automatically, and asks for your approval on anything else; switching to **Ask**, **Accept Edits**, or **Auto** sets Antigravity's `default`, `accept-edits`, or `auto` mode. Send a follow-up to continue the same Antigravity conversation. While a reply is still running, the message field says **Add to the reply**. What you send there goes to Antigravity right away, and it reads it after its current step, so you can steer the reply without stopping it, unless you changed permissions or skills mid-reply. All Antigravity chats in a window share one Antigravity process, so follow-ups start quickly. Pre starts it with your first message and stops it when you close the window or quit Pre (or after **Settings → Agents → Antigravity Idle Timeout** when enabled; Off by default). If it quits unexpectedly, your next message starts it again and picks up the conversation. Click Stop to interrupt the turn. Other chats keep going.

If the chat shows **Sign In…**, click it to run `agy acp --login` in a terminal, then send your message again. If the CLI isn’t on your PATH, set **Settings → Agents → Antigravity Binary**.

## Use another account in some folders

Agent profiles let you use, say, a work account in your work folders and your own account everywhere else. Open **Settings → Agents → Profiles**, click **Add Profile**, give it a name, and click **Add Folder…** to choose the folders it covers. Each profile has its own config folder for each agent: Claude Code (`CLAUDE_CONFIG_DIR`), Codex (`CODEX_HOME`) and Antigravity (`--gemini-dir`). Pre suggests folders such as `~/.claude-<name>`, never one another profile uses or that already exists. Until an agent has created its folder, renaming the profile renames the suggestion too; after that, renaming keeps the folder, so you stay signed in. Leave a config folder empty to keep that agent on its default account.

A window uses the profile whose folder contains its main folder; the most specific folder wins. Reference folders don't count. With no match, agents use their default accounts. The chat shows the profile's name beside the model picker, or nothing for the default accounts. Click the name to open **Settings → Agents → Profiles**, where **This Window** shows it too.

A new config folder starts signed out and empty: the first chat shows **Sign In…**, which signs in under that profile. Settings, MCP servers, history and Claude Code’s own skills and plugins come from the profile’s folder, not the default one. Pull request drafts use the profile too. Usage is tracked for each profile separately.

Profiles are stored only in your global settings, so a repository's `.pre/settings.json` can't choose an account. To add environment variables for a profile, click **Open JSON**:

```json
"agent.profiles": [
  {
    "name": "Acme",
    "folders": ["~/work"],
    "claudeConfigDir": "~/.claude-acme",
    "codexHome": "~/.codex-acme",
    "antigravityDir": "~/.gemini-acme",
    "environment": { "HTTPS_PROXY": "http://proxy.acme:8080" }
  }
]
```

If you change a window's profile, an existing chat continues in a new session under the new profile, with its recent history, and any session grants or pending approvals from the previous profile are cleared. Renaming a profile, or switching to one that uses the same config folder for that agent, keeps the session.

On Mac and iPad, Pre saves profile names and config folders when you pause typing, press Return, or close Settings. Undo a change before the pause and Pre keeps the original value.

### Remote host profiles

On Mac and iPad, in **Settings → Agents → Profiles**, each configured execution host has a section where you can add or edit trusted host profiles (stored in `~/.pre/agent-profiles.json` on that host) and choose which host profile to bind to the current project (or **Default** for the host's default CLI accounts). Provider credentials stay on the executing machine, and project-to-host bindings are stored on this device only (never in repository settings). If another device changed the host's profiles since you loaded them, your edit isn't saved; Pre shows the current list so you can make it again. Removing a profile keeps projects bound to its name, shown as **(not on host)**, until you choose another. **Add Host Profile…** asks for a name; reusing a removed profile's name reconnects the projects still bound to it, on every device. [Chats on that host](#chat-on-a-host) use the chosen profile. If it was removed from the host, the chat says so instead of using another account.

## Agent usage

Each chat’s top toolbar shows compact dual-ring gauges labeled `5h` (5-hour) and `7d` (weekly): the outer ring shows token usage and the inner ring shows elapsed time within the window. The outer ring tints orange when usage runs ahead of elapsed time (10+ percentage points ahead) and red when well ahead (25+ points) or at the limit, switching to a dashed ring once the window resets. Hover for exact usage and elapsed percentages, click to see progress bars with elapsed-time markers, reset countdowns, and a **Refresh** button, or open **Settings → Agents → Usage** to view all providers together.

Usage stays separate for each account. If another device changes a host profile’s config folder, click **Refresh** to see usage for the new folder.

Pre updates usage automatically without spending model tokens:

- **Claude Code** reports 5-hour and weekly windows in every reply (`rate_limit_event`), and between replies Pre asks it directly with its `get_usage` request (zero turns, zero tokens) when a chat opens (if stale or reset) and when you click **Refresh**.
- **Codex** pushes updates during turns and refreshes via `account/rateLimits/read` when a chat opens (if stale or reset) and after a turn finishes.
- **Antigravity** refreshes via `agy -p "/usage" --output-format json` (zero turns, zero tokens) when a chat opens (if stale or reset) and after a turn finishes, showing both **Gemini Models** and **Claude and GPT models** pools.
