# On-device intelligence (AFM)

Pre uses Apple’s Foundation Model (AFM) on your Mac to suggest actions, refine searches, draft commit messages, name chats, and rank sidebar entries. Open **Settings → General → On-Device Intelligence** and use **On-Device Model** to turn these features on or off. When Apple Intelligence is unavailable, you can still open files, run commands, and search by typing directly.

## Preview an action

Press ⌘L and describe what you want, such as “run the test suite”. Press Tab to request or select a **Suggested Action**. Read the proposed action and its target, then press Return to confirm. Suggestions can invoke an editor command, run a configured task or terminal command, start a file search, draft a Git commit message, or send a message to a chat.

## Ask about Pre

Ask how Pre works, such as “How do I use worktrees in Pre?” Under **Answer from the User Guide**, AFM answers in a sentence or two from the matching Guide section. Press Return on the row below the answer to open that topic. When the Guide doesn't cover the question, you get a suggested action instead, and **Ask in New Chat** is still there for anything longer.

Ask a question about your code, such as “why does the sidebar reorder”, and the suggestion is **Ask in Chat**: Return starts a chat and sends your words as typed. Name an active chat, as in “in the parser chat, ask which case fails”, and the suggestion is **Send** to that chat instead. Anything you had typed in that chat stays in its message field.

For a preference, try “make font size 15”. Open the suggestion to see the current value, proposed value, and scope in Settings. Choose **Apply** to save it or **Cancel** to keep the current value.

## Turn a question into a search

Press ⇧⌘F and ask “Where do we parse tasks.json?” in **Find in Files**. Click the sparkle button to request a search pattern and file filters. Choose **Edit** to adjust the proposal or **Use Search** to run it.

By default, Pre also proposes actions and searches as you type. Turn off **Auto-Predict Intent While Typing** to request them manually with Tab or the sparkle button.

## Read matches in relevance order

After a search, AFM can rank the matching files using excerpts from the matched lines. The **Relevance** button appears when Pre has applied that order. Click it to restore path order. Once you open a match, Pre keeps the results in place.

## Understand the sidebar order

AFM can move a suggested sidebar entry higher when it relates to your recent work, such as a file with a build error. Hover over the entry to read its ranking reason. Pre holds the order steady while the pointer or keyboard focus is in the sidebar. Entries show up right away without waiting for AFM to re-rank. A file, folder, terminal, chat or build you open or start goes to the top of the dynamic section. A new commit goes at the top of its group, and a terminal you close becomes a past terminal in the same spot. Commits always stay newest first. AFM may move these entries when it re-ranks. Pinned entries keep their place.

## Chat titles

A new chat is first titled with the first line of your message. When the agent's first reply finishes (or you stop it), AFM reads your message, the start of the reply and the files it changed, and replaces that title with a short name such as “Fix lexer crash on empty file”. This happens once per chat, and the title is saved with the chat. Chats started from a plan step keep the step's name. If the pointer or keyboard focus is in the sidebar, the new title waits until you move away.

## Draft a commit message

In **Changes**, when **Auto-Generate Commit Message** is on (the default in **Settings → General → On-Device Intelligence**), AFM automatically drafts a commit message from the files and diffs in the current commit scope and shows it as gray placeholder text in the commit field. Pre also pre-drafts silently in the background after an agent run finishes editing files, and discards the draft if files or commit options change before you commit. Clicking **Commit** with an empty field uses that suggested message. Click the sparkle button beside the commit options menu to insert the generated message into the field as editable text, or to generate one manually when auto-generation is off. If you start typing while AFM is running, Pre keeps your text instead of overwriting it.
