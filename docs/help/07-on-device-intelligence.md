# On-device intelligence (AFM)

Pre uses Apple’s Foundation Model (AFM) locally on your Mac to suggest actions, answer Pre questions, plan natural-language searches, suggest chat context, draft commit messages, name chats and terminals, and surface related hidden sidebar entries. Toggle it under **Settings → General → On-Device Intelligence → On-Device Model**. When Apple Intelligence is unavailable, all direct commands, file opening, and searches keep working as usual.

| Feature | Where it appears | Example |
| --- | --- | --- |
| **Action preview** | `⌘L` + `Tab` | “run the test suite” → runs your test task |
| **User Guide Q&A** | `⌘L` | “How do I use worktrees in Pre?” → short answer + topic link |
| **Natural-language search** | `⇧⌘F` + sparkle button | “Where do we parse tasks.json?” → multi-filter search plan |
| **Relevance ranking** | `⇧⌘F` natural-language results | Ranks matched files by excerpt relevance |
| **Context suggestions** | Chat `+` Context picker | Ranks existing files, problems, or results matching your draft |
| **Extra sidebar entries** | Limited sidebar groups | Surfaces one hidden entry tied to your current work |
| **Chat titles** | Sidebar chat row | Replaces first-line title with a short summary after turn 1 |
| **Terminal titles** | Past Terminals and chat Context picker | Labels a finished terminal from its recent commands |
| **Commit messages** | **Changes** commit box | Pre-drafts a commit message from the current diff |

## Preview an action

Press **⌘L**, describe what you want, and press **Tab** to request or select a **Suggested Action**. Review the proposed action and target, then press **Return** to confirm.

- **Run a command or task**: “run the test suite” or “open terminal”.
- **Change a setting**: “make font size 15” opens a preview with the current value, proposed value, and scope; choose **Apply** or **Cancel**.
- **Ask about your code**: “why does the parser skip empty lines” suggests **Ask in Chat** (starts a chat with your exact words).
- **Send to a named chat**: “in the parser chat, ask which case fails” suggests **Send** to that active chat without disturbing anything typed in its field.

## Ask about Pre

Type a question about Pre in **⌘L**, such as “How do I use worktrees in Pre?” or “What does pinch in do?” Under **Answer from the User Guide**, AFM replies in a sentence or two grounded in the matching guide section. Press **Return** on the row below the answer to open that topic. If the guide doesn’t cover it, Pre offers a suggested action or **Ask in New Chat**.

## Turn a question into a search

1. Press **⇧⌘F** to open **Find in Files** and type a question, such as “Where do we parse tasks.json?”.
2. Click the sparkle button to propose a structured search plan combining local filters—symbol declarations (`symbol:`), file paths (`path:`), file-level co-occurring terms (`all:`), literal text, or regex—along with content scope (**Code**, **Tests**, **Docs**) and Git scope (**Modified**, **Recent**). Before asking AFM, Pre looks up file names and declared names in your workspace that match words in the question, so the plan uses names that exist rather than guesses. A Git scope is used only when the question mentions Git, commits or your changes.
3. Choose **Edit** to adjust the primary query and filters, or **Run Plan** (or **Use Search**) to execute all clauses in parallel and merge the real matches.

By default, Pre also proposes actions and searches as you type. Turn off **Auto-Predict Intent While Typing** in Settings to request them only via **Tab** or the sparkle button.

## Suggested chat context

When you open the chat **+** Context picker, AFM can rank existing workspace candidates—such as current problems, your editor selection, Find results, uncommitted Git changes, the file you're editing, files whose names or declarations match your draft, builds (including whether they failed), or skills—against your draft and show up to three under **Suggested** with a one-line reason. Manual choices remain immediately available, and nothing is attached until you click it. Items already attached to the draft or pinned to the chat aren't suggested again.

## Read matches in relevance order

After a natural-language search plan, AFM can re-order matching files using excerpts from the matched lines. Click **Relevance** to switch back to path order. Plain text and regex searches stay in fast path order. Once you open a match, Pre holds the result list steady.

## Understand the sidebar order

Pre’s deterministic curated ranker orders dynamic sidebar entries by live signals (build errors, unsaved edits, recent edits, unreviewed agent changes, open panes, Git status, and recency). Hover over an entry to see its ranking reason.

- Entries appear immediately when opened or started, moving to the top of the dynamic section.
- Pre freezes the order while your pointer or keyboard focus is in the sidebar.
- Commits always stay newest first, and pinned entries keep their place.

### Row limits and extra entries

**Settings → Sidebar** limits how many closed files, folders, past terminals, commits and past chats show. Open entries and files with unsaved changes never count toward these limits. Entries with build errors or unreviewed agent changes take the limited rows first.

With **Suggest One Extra Entry per Group** on (the default, when the on-device model is on), AFM can show one more entry in a limited group when it relates to your current work, such as an older commit that touched a file with errors. Hover it to see a reason starting with “Suggested”. Turn the switch off to keep each group at its exact limit.

## Chat titles

A new chat starts titled with the first line of your message. After the agent’s first reply finishes (or you stop it), AFM reads your prompt, the start of the reply, and changed files, replacing the title once with a concise name such as “Fix lexer crash on empty file”. Chats started from a plan step keep the step’s name. If focus is in the sidebar, the rename waits until you move away.

## Draft a commit message

In **Changes**, when **Auto-Generate Commit Message** is on (the default), AFM drafts a commit message from the files and diffs in the current commit scope and shows it as gray placeholder text. Pre also pre-drafts silently after an agent finishes editing files, discarding the draft if files or commit scope change. Click **Commit** with an empty box to accept it, or click the sparkle button to insert it as editable text (or draft on demand when auto-generation is off). Typing in the box always keeps your text.
