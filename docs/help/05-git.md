# Git and worktrees

Inspect diffs, stage individual hunks, commit changes, manage branches, and work in parallel checkouts from **Changes** and **Worktrees**.

On iPad, **Changes** in the sidebar and toolbar shows the same file count, including changes on hosts for the current branch. The number disappears when there are no changes.

## Workspaces

Open the root of a Git project and use **Main** at the top of the sidebar. Choose **New Workspace…** and enter a branch name. An existing branch opens at its own tip. A new one starts at the latest commit of the workspace whose menu you used, which the dialog names. You can give the workspace a different name.

Each workspace has its own checkout, open panes and splits. Switching leaves edits and running work in place.

With more than one workspace, they appear as a row of icons at the top of the sidebar. The current one shows its name in its color, and a dot marks a workspace with something unread. To switch:

- Tap or click an icon.
- Swipe left or right across the row, with a finger on iPad or two fingers on a trackpad. A short swipe springs back.
- Choose it by name from **Workspace → Workspaces** on Mac or **⋯ → Workspaces** on iPad. This also shows each branch and works with the sidebar hidden.

The sidebar then changes in place. Entries both workspaces have stay where they are, and the others fade in.

Touch and hold (or right-click) an icon to see its name and branch. Choose **Edit Workspace…** there to change the name, color or icon, **New Workspace…** to add another, or **Delete Workspace…** (not for the first workspace). The **Workspaces** menu has the same commands for the current workspace.

**New Workspace…** is also in the branch menu, under **New Branch…**, and in the command bar (**⌘L**). From there, a new branch starts at the current workspace’s latest commit. You can give the command a shortcut in **Settings → Keyboard Shortcuts**.

In **Edit Workspace…**, choose a local **Base Branch** or select **Automatic** to follow the project’s default branch. Choose **Done** to save. The choice follows the checked-out branch and controls **Update from Base** and **Sync and Merge**. It doesn’t merge or switch branches. The default branch itself and a detached HEAD have no base selector.

If the saved base is missing, the editor shows its name and the fallback. Choose **Automatic** to forget the missing base, or pick a replacement.

If Git can’t read a workspace, the reason appears under the row with **Return to Main**. With the sidebar hidden, choose **Main** from the **Workspaces** menu. Open a recent file, chat, terminal or task run labeled with another workspace’s name to go there. Dragging a shared row opens it in its own workspace, using the focused pane there for placement. On iPad, **Peek** also switches to that workspace and opens a popup. An empty pane offers active items from the current workspace only. All workspaces use the project’s [tasks](04-terminal-and-tasks.md) and settings. On iPad, editing the tasks file switches to **Main**.

Use the branch menu to change branches in place without changing the layout. Finish running work and save unsaved files first. To work in parallel, create another workspace.

**Delete Workspace…** removes the additional local checkout and its local history, including ignored files. Commit or discard changes first. The local branch stays available. The original project folder stays in place. If a checkout is missing or Git can’t read it, Pre shows the reason and offers **Delete Anyway**. That skips the check for uncommitted changes. Files left in the checkout go to the Trash on Mac and are deleted permanently on iPad.

## Clone a repository on iPad

Choose **Projects › + › Clone Repository…**. Enter an HTTPS or SSH address, or choose **Copy from Host** for a repository that’s only on an execution host. Preview the branch, check the new folder name and destination, then choose **Clone** (**Copy** for a host). Use a new name even if an existing folder is empty.

For a host, first verify it in **Settings › Hosts**. Enter the full physical path to a checkout owned by your SSH account. The checkout needs its own `.git` directory and a checked-out local branch with commits.

This is a one-time copy of that branch’s committed history. Uncommitted changes, other branches, remotes and Git sign-ins stay on the host, and the copy doesn’t stay connected to the original. If the repository is also on a server such as GitHub, clone its URL instead so you can fetch and push. Turn on **Run on this host** to run the copy’s work there, in a [worktree of its branch](10-execution-hosts.md#workspace-checkouts).

## Stage and commit changes

1. Open **Changes** in a Git workspace. Click a group heading to collapse or expand it. The file count and line totals stay visible.
2. Click a file to view its diff. Files with open diffs are highlighted.
3. Stage the whole file or individual hunks (use **Unstage** to move staged changes back to the working tree).
4. Enter a message in the commit box at the bottom of **Working Changes** and click **Commit**. The box appears once there's something to commit.

Choose what **Commit** includes from the menu beside the commit field (Pre remembers your choice across windows, projects and launches, on Mac and iPad):

| Commit scope | What is committed |
| --- | --- |
| **Automatic** | Staged changes if any exist; otherwise every tracked change |
| **Staged Only** | Only staged changes |
| **All Tracked Changes** | Every modified or deleted tracked file |
| **All Including New Files** | Tracked changes plus untracked files |

If the repository uses a Git filter whose program isn't installed, such as Git LFS without `git-lfs`, Pre doesn't stage, commit, discard or switch branches. Changes shows which program is missing. Install it and try again.

Right-click or touch and hold a file for **Discard Changes**. For the whole group, open **…** in its heading and choose **Discard All…**. Pre asks for confirmation.

**Discard Changes** restores tracked files to their staged contents. Untracked files move to the Trash. If Pre can’t find or create the Trash on that volume, you can still stage untracked files, but you can’t discard them.

## Diff layout (Split and Unified)

Diff views — working changes, file comparisons, commits, branch changes, and chat change reviews — support both a GitHub-style **Split** (side-by-side two-column) layout and a single-column **Unified** layout.

- Choose **Split** (default) or **Unified** under **Settings → Editor → Diffs → Diff Layout** (`editor.diffLayout`). You can set it globally or override it per workspace.
- Both layouts show file cards (with status, binary and mode-change badges, and both names for a renamed file), tinted hunk headers, line-number gutters, row shading, and intraline change highlights.
- **Split** places old and new code side by side in wide panes, and automatically falls back to **Unified** in narrow panes, splits, and popups without changing your setting.
- **Unified** stacks removed and added lines in a single column with dual old/new line-number gutters and multi-line text selection for copying code.

Drag across lines to select and copy code. In Split, selection stays on the side where you begin. Click or drag line numbers to select whole lines. Right-click for additional copy options.

Click the speech bubble with a plus (**Add Hunk to Context**) in any hunk header to pin that hunk and its file path to the chat on screen, or choose a chat when none or several are shown (see [Chats](08-chats.md#which-chat-receives-it)). Both Split and Unified attach the changes as a unified diff. Long hunks may be truncated.

Double-click a word or triple-click a line. Extend with Shift-click or Shift-arrow. **⌘A** selects the displayed code in the current file on the active side. Press **⌘C** to copy or **Esc** to clear. Selections can cross hunks within one file. Copy skips omitted lines, headers, line numbers, and alignment gaps. Wrapping adds no line breaks. In chat reviews, selecting code leaves attachments unchanged.

In Unified, Copy includes both removed and added lines in display order. Replaced lines stay separate even when the old file had no final newline. **Copy Old Code** and **Copy New Code** include context and only the chosen version. A command is disabled when the selection contains no code from that version. **Copy as Diff** adds markers for a readable excerpt that may not apply as a patch. Combined merge diffs keep their parent markers and offer no old or new version commands.

When resizing changes the layout, a selection stays only if the same characters remain contiguous on one side or in Unified. Mixed old and new selections clear when switching to Split.

Plain unified patches with multiple `---` and `+++` file pairs show each file separately. File headers stay out of copied code.

On iPad, `.diff` and `.patch` files preview with the same layouts and selection rules (see [Projects on iPad](01-workspaces.md#projects-on-ipad)).

Press **⌘F** in a diff to search. Moving to the next or previous match scrolls it into view.

A commit opens as one scrollable patch across all its files. Changes without text hunks, such as a rename, appear as file headers. Combined merge diffs use **Unified** with one marker per parent and line numbers for the merged result. Click the **Outline** button in the header bar of a commit, diff, file diff mode, or chat change review to jump between changed files or hunks (filterable when there are five or more items), or jump to the top, bottom, or Find. Right-click the header bar to show or hide it.

## Browse commit history

Open **Changes** to see working changes and commit history together. Wide panes show them side by side. Narrow or tall panes stack them. Drag the divider to resize the sections, or click the clock button at the top right of **Changes** to hide or show commit history. Pre remembers the divider position separately for each layout, even after you quit. Scroll to the end to load older commits in batches of 200. Filter loaded commits by subject, author or hash. In the file explorer, right-click a file and choose **View File History** to see commits affecting its path. Choose **Show All Commits** to return to repository history. Click a commit to inspect its patch (right-click a row for **Open**, **Open as Popup**, or **Copy Commit Hash**). You can also right-click any commit in the sidebar and choose **Show Commit History in Changes**.

### Go back to an earlier commit

Right-click a commit in commit history:

- **Undo Commit** (latest commit only) moves the branch back one commit and keeps its changes staged, with its message back in the commit box. It works for any commit, including ones an agent or the terminal made. If the commit was already pushed, the next push needs **Force Push**.
- **Amend…** (latest commit only) shows the commit box with that commit's message, even with no changes, so you can edit the message or add staged files.
- **Revert to This Commit** stages your files exactly as they were at that commit and fills in a message such as `Revert to 1a2b3c4 (Fix login)`. Review the staged changes, then click **Commit**. This adds a new commit that undoes everything after that one, so history stays intact and the branch pushes normally. Pre asks first, because uncommitted changes get replaced, and so does any untracked or ignored file (such as `.env`) at a path the commit has. Other untracked and ignored files stay.
- **New Branch from Commit…** creates a branch starting at that commit. By default it switches this checkout to the new branch, and your uncommitted changes come along when they don't conflict. Turn on **Create in New Worktree** to make it in a separate folder that opens in its own window, leaving this checkout as it is. Use this to try a different approach from an earlier point while the current one keeps going. The switch starts on while a chat or task is running in the window.

## Review a whole branch

Click **Branch Changes** (beside **Working Changes**) at the top of **Changes** to see everything your branch's commits change, the way a pull request shows it. Each file lists its status (added, modified, deleted, or renamed with its old name) and its added and removed line counts; the header shows how many commits and files the branch has. Click a file to see its combined diff with old and new line numbers. This view is read-only and includes committed work only; uncommitted edits stay under **Working Changes**.

**Compared with** shows the base. Pre compares from the point where your branch left the base (its merge base), so new commits on the base don't show up as yours. By default the base is your pull request's base branch when the branch has one, otherwise **Settings → General → Workspace → Default Branch** (`workspace.defaultBranch`) if set, otherwise the remote's default branch (such as `origin/main`), or a local `main` or `master`. Pick any other local or remote branch from the menu; Pre remembers the choice for each branch until you close the window or, on iPad, leave the project. This works without the GitHub CLI.

Branch Changes works the same on iPad, except that Pre doesn't read pull requests there, so the default base starts from **Settings → General → Workspace → Default Branch**.

## Drafted commit messages

When On-Device Intelligence is available and **Auto-Generate Commit Message** is enabled in Settings, Pre drafts a commit message from the included changes and the chats that made them, and shows it as gray placeholder text on Mac and iPad. Click **Commit** with an empty field to use that suggestion, or click the sparkle button beside the commit options menu to insert it as editable text (or draft one on demand when auto-generation is off). Choosing **Amend Last Commit** in the menu beside **Commit** fills the field with the last commit's message instead and doesn't draft a new one; turning it off brings the earlier suggestion back. Switching branches, or anything else that changes the latest commit, turns **Amend** off; a message you edited stays. Pre never commits automatically.

The model runs on your device. It reads what you asked and the start of the reply in up to three chat turns whose edits are in the commit. Turns that were already committed or undone are left out. Changes no chat made are described from the diff alone.

For [changes on a host](#changes-on-a-host), the draft uses the chats on this device and the list of files. If no chat made the changes, nothing is drafted until you click the sparkle button, which reads the largest changed files from the host.

## Branches and remotes

In both **Working Changes** and **Branch Changes**, use the fixed toolbar to create or switch branches, **Fetch** remote updates, **Pull** incoming commits, and **Push** local commits. Use **Cherry-Pick** in the branch menu for a single commit. Choosing a branch open in another workspace takes you there.

While a branch is being checked out, the title bar and **Changes** show its name with a spinner in the title bar, and you can’t commit on this device, merge, fetch, pull or push until it finishes.

The branch menu in the title bar and **Changes** names the branch the current one was created from, such as `main`:

- **Update from “main”** merges its latest commits on this device into your branch. To include commits from a remote, pull that branch first.
- **Sync “main” and Merge** does the same, then merges your branch into `main`. You stay on your branch, and it's kept. If `main` is open in another workspace, its files update there. Nothing is pushed.
- Either one is gray and says **Up to date** when it has nothing to bring over: your branch has the latest commit of `main`, or `main` has yours. With a **Run On** host, Pre shows **Up to date** only after a successful check rules out additional commits there. Pre checks again when you return to the window.
- **Sync and Merge** is also gray when your current branch has uncommitted changes on this device or the selected host. The menu tells you where. Commit or discard those changes in **Changes** first.
- **Merge into** switches to any branch you pick, merges yours into it and keeps yours.

While one of these runs, the branch button in the title bar shows a spinner, then a checkmark for a moment when it finishes. **Changes** shows the result.

Pre initially uses the branch you started from in **New Branch…**, **New Workspace…** or **New Worktree**. If no base is saved or it’s missing locally, Pre uses the default branch when available. You can change the base in **Edit Workspace…**.

Use **Customize Toolbar…** to show or hide **Update from Base**. The default toolbar hides it. If you’ve already changed which buttons are visible, it may be enabled already.

When enabled, a button such as **Update from “main”** appears when your branch is behind its base on this device. Click it to merge the base’s latest commits into your branch. In a narrow window, only its down arrow shows. The base stays unchanged, and the button disappears when you catch up.

Before merging into another branch, commit or discard uncommitted files. **Sync and Merge** also needs work to be finished where the other branch is open, and no uncommitted edits there to files your branch changed. If something is in the way, Pre says what before it changes anything.

If **Sync “main” and Merge** stops for conflicts, they're in your branch and none of your commits are in `main` yet. With a host chosen under **Run On**, `main` on this device may already have caught up with its own newer commits from the host. Resolve them, choose **Commit Merge**, then choose **Sync “main” and Merge** again. **Merge into** can't pick a branch that's open in another workspace.

To bring another branch into the current one, choose **Merge from** and select it. Pre shows progress, then tells you what merged or whether you were already up to date. Choose **Delete Branch…** to remove the source branch after confirmation, or **Dismiss** to keep it.

A branch that's open in another workspace can't be deleted, here or on a host. Pre names the workspace. Delete that workspace or switch it to another branch first. The same goes for a branch in an unfinished rebase or bisect.

If Git stops for conflicts, **Resolve Conflict** opens the first unresolved file. On Mac, **Resolve with Chat** opens a local chat with the file list and a draft you can review and send. Review the resolutions and choose **Commit Merge** to finish. You can then delete the source branch.

If switching branches or merging would replace an ignored or untracked file on this device, such as `.env`, Pre names it and changes nothing. Move the file away, then try again.

When a host is chosen under **Run On**, merging and deleting branches [happen on that host](#merge-and-delete-branches-on-a-host) instead.

If a push or commit reports an error after Git already finished it (for example, the connection drops just as the remote accepts the push), Pre checks the repository and the remote before showing the error. When the commit was made or the remote already has your branch, Pre treats it as done, so you don't push or commit twice.

## Pull requests on GitHub

Local Git works without the GitHub CLI. To connect GitHub, install `gh` and run the sign-in command shown in **Changes**. For GitHub Enterprise, the command includes your server’s hostname.

When the branch's remote is on GitHub, a row under the branch controls in **Changes** shows the branch's pull request: its number and title (click to open it on GitHub), whether it's open, a draft, merged or closed, and its checks (a green check, a running clock, or a red cross with the number of failed checks).

Click **Create Pull Request…** and enter a title and summary. With On-Device Intelligence available, Pre drafts the title and a short bullet summary from the branch's commits and changed files; edit them freely, or click the sparkle button to replace them with a new draft. The base branch defaults to **Settings → General → Workspace → Default Branch** (`workspace.defaultBranch`) when set, or the remote's default branch otherwise; change it if needed, check **Draft** if it isn't ready for review, and press **Create** (⌘Return). Pre pushes the branch first if GitHub doesn't have all of it. If GitHub refuses, the error appears in the popover and your title and summary stay.

To have an agent CLI write the draft instead, choose **Claude Code**, **Codex**, or **Antigravity** under **Settings → General → Pull Requests → Draft Pull Requests With**. Pre sends it the branch's commits and diff once (Claude runs without tools, Codex in a read-only sandbox, Antigravity in plan mode with a sandbox) with the model set under Agents, using the same account as chats in this window (its agent profile, if one applies). Drafting takes a little longer; if the CLI fails, its message appears in the popover. The popover's header shows who wrote the current draft, such as **Drafted by Claude Code (sonnet)**, or **Drafting with …** while it runs.

The **…** menu at the end of the row opens the repository or the last pushed commit on GitHub and refreshes the pull request. Pre checks GitHub at most once a minute on its own, and right after you push. To see a file or commit on GitHub, choose **Open on GitHub** from its context menu, or from a file pane's title menu, which links the line at the insertion point when the file has no unpushed changes. The item appears only once GitHub has the commit or file, so push first to link new work.

### Checks and failing CI

Click the checks badge on the pull request row to list every check, failures first, with its workflow and result (Failed, Running, Passed, Skipped).

- **Failed GitHub Actions checks** show a chevron. Click one to load the log of its failed steps through `gh`, grouped by step, with error lines in red. **Fix Failing Check** starts a new chat with the end of that log attached and a prompt to fix it, ready for you to send; **Add to Chat** attaches it to a chat you already have.
- **Other checks** (other CI services and apps, or ones still running) open on GitHub, where their details live. If `gh` can't fetch a log, for example because it has expired, the log view says why and offers **Open on GitHub**.

### GitHub pane and review comments

Open the **GitHub** pane from **Git › GitHub**, the command bar (**⌘L**), the comment badge on the pull request row in **Changes**, or the **Comments** button in the title bar's pull request popover. It stays out of the sidebar until opened and can be pinned once open.

The header switches between three lists, each with a filter:

- **Current PR** — Shows the current branch's pull request summary, checks, and all comments: **Conversation & Reviews** (general PR comments and review verdicts) and **Review Threads** (inline file and line threads, with **Show Resolved** to include resolved threads). Click an inline review thread to open the file at that line.
- **PRs** — Lists the repository's open pull requests with their branch, author, draft status, and check state. Pull requests relevant to the current branch (the branch's own PR, stacked PRs targeting or targeted by it, `#number` references, or matching branch/file topics) move to a **Related to This Branch** section at the top, ordered by relevance. Click the current branch's PR to jump to its comments, or click another PR to open it on GitHub (right-click to switch to a local branch or attach it to a chat).
- **Issues** — Lists the repository's open issues with labels, author, and comment count. Issues relevant to the current branch (linked or referenced `#number` issues, issues matching the branch name, commits, or changed files) move to a **Related to This Branch** section at the top, ordered by relevance. Click an issue to open it on GitHub, or use **Start Chat** / **Add to Chat** to bring it into a conversation.

Files with inline review comments on the current branch's pull request also show gutter markers beside the referenced lines (a dot for a single line, a vertical bar for a multi-line range) and a speech-bubble button with the comment count in the pane header. Click the button to list the file's comments in a popover, with previous/next navigation; click a comment or its line label to jump to that line. Clicking a gutter marker jumps to the line and opens the popover at that comment. Outdated comments, and comments on removed lines, are listed but get no gutter marker, because their line numbers no longer match the file. Right-click the pane header to hide the button (**PR Review Comments**).

Click **Add to Chat** on any PR, issue, conversation comment, or review thread (or choose a thread from **PR Review Comments** in a chat's context picker) to attach it to a chat as context. When there is no pull request or `gh` isn't available, editing and local Git work unchanged.

## Work on a separate checkout

In a Worktrees popup, **New Worktree** opens the form in place.

Use Git worktrees to work on a second branch without stashing or disturbing your current checkout:

1. Open **Worktrees** from the title bar's branch menu, **Git › Worktrees**, or **⌘L** (once a repository has more than one worktree, **Worktrees** also appears in the sidebar automatically), and choose **New Worktree**.
2. Pick a new or existing branch and a destination folder (by default `<project>-worktrees/<branch>` next to your repository; Pre removes the `<project>-worktrees` folder automatically once its last worktree is removed and the folder is empty).
3. Open the linked worktree in its own Pre window to edit, chat, and run tasks independently.
4. Choose **Open Main Checkout** (from **Workspace** or **⌘L**) whenever you want to return.

A new worktree starts with the main checkout's choice under [**Run On**](04-terminal-and-tasks.md#choose-where-work-runs), then keeps its own choice. On a host it's a project of its own, with its own [worktrees there](10-execution-hosts.md#workspace-checkouts). When you remove a worktree here, Pre asks whether to delete those too.

## Resolve a conflict

Open a file under **Changes → Conflicts**, or choose the **Conflicts** view in a conflicted file's header. Each region shows Ours and Theirs, plus Base when Git includes it. Take either side or take both in order, or edit the result below. During a rebase, Ours is the rebased history and Theirs is the commit being replayed.

**Take Entire File** replaces the working copy with the selected side. Choosing a deleted side removes the file and stages its deletion. **Mark Resolved** saves your edits and stages the result. Pre asks before staging leftover marker lines. Once all files are resolved, use **Commit Merge** or **Continue** in Changes.

Git’s marker labels appear beside Ours, Base, and Theirs when available. Click a conflict heading to select its whole region in the editor. With the text selected, ⌘K includes that region in a new chat draft.

Use **Next Conflict** (⌃⌘↓) or **Previous Conflict** (⌃⌘↑) from the Go menu, command bar, or resolver arrows. Navigation wraps within the file. The counter shows your position among the remaining conflicts.

## Offline Git on iPad

Local iPad projects use embedded Git without needing a Git CLI or a server:

- **Initialize a repository** from the workspace `…` menu or the project folder's **New** menu.
- **Changes** appears in the sidebar once a project is a Git repository, with the same layout as on the Mac: **Working Changes** (including [changes on a host](#changes-on-a-host)) or **Branch Changes**, and Commit History beside or below them. Drag the divider to resize, or tap the clock button to hide history. Touch and hold (or secondary-click) any change or commit row for **Open**, **Open in Pane**, **Open to the Right**, staging/discarding, **Open File**, **Open File in Background**, **Open Folder**, **Copy Commit Hash**, **Undo Commit** and **Amend…** (on the latest commit), **Revert to This Commit**, and **New Branch from Commit…**. Leaving a project clears its draft commit message, **Amend**, **Sign Off** and **Skip Hooks**; the commit scope stays.
- **Amend, Sign Off, Merge Branch and Cherry-Pick** work as on the Mac. Merging or cherry-picking asks you to commit or unstage staged changes first. If it stops on a conflict, resolve the files in Changes, then **Commit Merge** or **Continue**. Until then you can't create or switch branches.
- **Stage or discard hunks** directly from each hunk header in a file's diff; discarding files or hunks, aborting an operation, and taking an entire conflict side always confirm first with Cancel as the default.
- **Mark Resolved** and **Mark All Resolved** save edits to the selected conflicted files before staging, and ask first if conflict markers remain. If a save fails, staging stops. If **Continue** reaches another rebase conflict, open files refresh to show it. If Git on a computer set aside uncommitted edits when it started the rebase (`rebase.autoStash`), **Continue** and **Abort** refuse; finish the rebase there so the edits are restored.
- **Undo** after a commit keeps the changes staged. Creating or switching branches clears this option.
- **Author identity** can be set under **Settings › Git** (used when the repository has no local `user.name` and `user.email`).
- **Limitations and recovery**: repositories using features embedded Git cannot honor (hooks, clean/smudge filters such as Git LFS, submodules, reftable, or SHA-256) show a banner in Changes and refuse unsafe writes before touching anything. **Skip Hooks** lets you commit when the only hooks are ones it skips (`pre-commit`, `commit-msg`, `pre-merge-commit`). Commented-out filter rules in Git attributes files don’t block writes. If a prior interruption leaves a stale `.lock` file, Changes offers a confirmed **Remove Lock…** action.

## Remotes on iPad

Local iPad projects clone, fetch, pull and push with embedded Git, without Pre Server, a Mac or the GitHub CLI.

**Clone a repository**: in Projects, tap **+ › Clone Repository…**, enter the repository's `https://` or SSH address and a project name, and tap **Preview**, then **Clone**. For a private `https://` repository, also enter your user name and a password or access token (for GitHub, a personal access token). The project appears under **On This iPad** only once the whole clone has arrived, so an interrupted clone leaves nothing behind.

**Fetch, Pull and Push** work from the branch controls in **Changes**, as on the Mac:

- **Pull** fast-forwards, or merges and commits. If the merge conflicts, Changes shows **Merging** with the conflicted files; resolve them, then **Commit Merge**. Pull refuses before changing anything if it would overwrite your uncommitted edits. Pull with rebase (`pull.rebase`) isn't available on iPad yet.
- **Push** sends the current branch to its upstream, or publishes a new branch to `origin`. If the remote has commits your branch lacks, Pre offers **Pull** or **Force Push**. Force Push replaces the remote branch only while it's still where this iPad last fetched it.
- Commit while offline and push later. A failed push, refused sign-in or lost connection never changes your commits or files. If the connection drops just as the server accepts a push, Pre asks the server whether it has your commit and treats the push as done.

**Sign-in**: when a server asks for credentials, or refuses the saved ones, Pre asks for a user name and access token and tries again. Pre saves them in this iPad's Keychain only after they work, and **Settings → Git** lists them; swipe left to remove one. These are separate from the sign-ins of execution hosts.

**SSH remotes** (`git@github.com:owner/repository.git` or `ssh://user@host/path`) sign in with this iPad's own SSH key instead of a token:

1. Enter the SSH address in **Clone Repository…**, then tap **Copy Public Key**.
2. Add the key to your account on the server (on GitHub, **Settings › SSH and GPG keys**), or to `~/.ssh/authorized_keys` on your own server.
3. Tap **Preview**. The first time, Pre shows the server's key. Compare it with the fingerprint the server's owner publishes, then tap **Trust**.

If a server's key later changes, Pre stops before sending anything. Tap **Forget Old Key** only if you know why it changed; Pre then shows the new one. Trusted keys are shared with [execution hosts](10-execution-hosts.md). Keys from other devices, passwords and jump hosts aren't supported, and the server must offer an Ed25519 or ECDSA key.

**Supported remotes**: SSH, and `https://` URLs with the server's certificate checked against the trusted certificates on the iPad. Pre won't connect to a server whose certificate isn't trusted, and sends nothing to it. `git://` and plain `http://` to another machine aren't supported.

## Changes on a host

Work on a host happens in [a workspace checkout](10-execution-hosts.md#workspace-checkouts) there. With a host chosen under **Run On**, commits are made there, and **Working Changes** starts with a section for it, such as **main · nuc**. The commit box at the bottom names the branch and host. This works the same on Mac and iPad.

- **See a change.** Click or tap a file to open its diff as a popup, or in a blank or provisional pane in a split layout. On Mac, **⌥-click** opens it in a pane and **⌘-click** in a split to the right. Right-click or touch and hold for the same choices.
- **Other branches.** Only the branch checked out here is shown in full. Others with uncommitted changes are listed under **Also Uncommitted on** the host. Choose **Switch** to check one out here. **Changes** in a chat also shows that chat's branch.
- **Another host.** When a host you haven't chosen has work on your branch, a line says so. Choose **Run On** and its name to see and commit it. With **This Mac** chosen, commits are made on the Mac.
- **Discard the host's work.** Choose **Reset Host to Local…** in the section's **…** menu. Pre lists the commits and uncommitted files that are only on the host and asks first. Ignored files stay.
- **Refresh.** The section updates after a task, reply or terminal command ends there. Use the refresh button after edits made outside Pre.

The **Changes** count in the sidebar includes the host's uncommitted files on your branch.

### Files on this device

Files you changed here are listed under **On This Device**. Work on the host doesn't see them until you move them.

- **Move All to** the host, or the arrow beside one file, moves uncommitted files there, still uncommitted. They go from this device once the host has them. Then commit them in the host's section.
- If the host has its own version of a file, Pre names it and moves nothing. Move the other files one by one, and copy or discard that one.
- If a change is only staged, because the file itself is back to the last commit, Pre names the file and moves nothing. Commit or unstage it first.
- Save unsaved edits first. Files in `.pre` always stay here.
- **Discard** puts a file back to the last commit.

If a pull stops with conflicts here, finish or abort it here. The usual commit box is shown until then.

### Commit on a host

Enter a message in the commit box at the bottom and choose **Commit**. It commits the files listed there, then moves your branch here forward to the new commit. Your uncommitted edits stay as they are.

- **Choose files.** Use the checkmark beside a file to leave it out. It stays uncommitted on the host. A file’s context menu also has **Include Only This File** and **Include All Files**. A merge or cherry-pick always takes every file.
- The commit has your Git name and email, but it isn't signed.
- **⌘Return** commits the box you're typing in, otherwise your branch on the chosen host.
- If a file changed on the host after you looked, nothing is committed. Check the list and commit again.
- If files here are in the way, the commit waits on the host and Pre names them. Move them elsewhere or discard them, then choose **Bring Commits Here**.

Git hooks that are active on the host run as they do for `git commit` there. To commit without `pre-commit` and `commit-msg`, turn on **Skip Hooks** in the menu beside the message.

- **A hook stops the commit.** Its output appears in the host section, and your message stays. Check the files, then commit again.
- **A hook takes too long.** Choose **Cancel Commit**. If the commit was already made, it stays.
- **A hook adds files you didn't choose.** Pre names them. **Undo Commit** takes the commit back and keeps every edit. **Keep Commit** accepts it. Until you choose, the commit doesn't come to this device.

### Amend, undo, cherry-pick and revert on a host

With a host chosen, these happen there too, and your branch here follows. If the host can't be reached, nothing changes.

- **Amend Last Commit** is in the commit options menu, the section's **…** menu and Commit History. Edit the message, choose files and choose **Amend**.
- **Undo Last Commit** (**Undo Commit** in Commit History) takes the commit off your branch on both sides. Its changes stay on the host, uncommitted, and its message returns to an empty commit box.
- **Cherry-Pick Commit** applies a commit from this device on the host. Commit the host's uncommitted files first. If there are conflicts, resolve them [as for a merge](#resolve-conflicts-with-a-chat) and commit, or choose **Cancel Cherry-Pick**.
- **Revert to This Commit** gives every file on the host the version it has in that commit, for you to review and commit. Pre asks first and says how many uncommitted files it replaces. New files that aren’t in that commit stay, even if they were staged.

If files here are in the way of amending or undoing, Pre names them and changes nothing. If you already pushed a commit you then amend or undo, or another device has it, that copy keeps the old commit.

### Pulled commits

After **Pull**, Pre sends the new commits to your branch's worktree on the chosen host. If something there is in the way, such as uncommitted files, the section says how many commits aren't there yet. Choose **Send Commits** once it's sorted out.

### Commits made in a terminal or by an agent

These stay on the host until the next run there, or until you choose **Bring Commits Here** in the section. Your branch moves to exactly those commits. Pre never pushes them.

### New commits on both sides

If you committed here and on the host, Pre lists both sides' commits and changes nothing until you choose, in the section or before a run:

- **Merge Local into Host** merges on the host and brings the result here. Commit the host's uncommitted files first.
- **Merge Host into Local** merges here, and the result goes to the host with the next run. It's only offered for a host that isn't chosen under **Run On**, and the branch must be checked out here.
- **Reset Host to Local…** discards the commits and uncommitted files that are only on the host. Pre lists them and asks first. Ignored files stay.

### Resolve conflicts with a chat

When **Merge Local into Host** finds conflicts, the merge stays in progress on the host. Choose **Resolve with Chat** to open a new chat in that worktree, with a prompt for you to read and send. **Cancel Merge** puts the worktree back to its last commit. **Later** leaves the merge in progress; its section has the same choices.

Files with conflicts can also be resolved in a terminal there. When the section says no conflicts are left, choose **Commit** to finish the merge.

### Merge and delete branches on a host

With a host chosen under **Run On**, merging happens in the target branch's worktree there, and the result then comes here. If the host can't be reached, nothing is merged or deleted. For **Merge into**, commit the files of both branches there first. **Sync and Merge** merges the other branch into yours on the host, then updates that branch on this device. Its worktree on the host gets the commits the next time you use it. For **Merge from** and **Sync and Merge**:

- **Uncommitted files in the branch you merge.** Only commits merge, so Pre asks first. **Show in Changes** lists the files to commit; then merge again. **Merge Without Them** merges the commits there are.
- **Uncommitted files in your own branch on the host.** Commit them first.
- **Conflicts.** The merge stays in progress on the host. Choose **Resolve with Chat**, **Cancel Merge** or **Later**, as [above](#resolve-conflicts-with-a-chat). Your files here don't change until you commit the merge.

**Delete Branch…** deletes the branch here and its worktree on the host. Pre asks once and lists the commits and uncommitted files that can be lost. If something is still running there, stop it first.

With **This Mac** chosen, or no host on iPad, merging uses only this device. Deleting a branch then asks separately about its worktrees on hosts.

### Files on a host

A file link in a [chat on a host](08-chats.md#chat-on-a-host) or a path in a [host terminal](04-terminal-and-tasks.md#terminals-on-a-host) opens your local file when it's certain to be the same. Otherwise it opens the host's version, read only.

The view buttons in the pane header switch between **Remote File**, **Remote Changes** and, for formats Pre can preview, **Remote Preview**. An HTML preview uses the images, styles and scripts on this device. **Open Local File** opens the file here when its branch is checked out. Use the refresh button to read the host again.

You can also open files outside your branches that your account on the host can read, such as `/var/log/app.log` or `~/notes.txt`. These have no **Remote Changes**.

Pre shows the first 1 MB of a larger text file and keeps the text in memory only. Images, PDFs and other [files with a preview](02-editing.md#file-previews) open up to 50 MB, from a temporary copy that Pre deletes when it's no longer needed. Pre can't show folders or other files that aren't text.
