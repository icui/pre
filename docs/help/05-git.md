# Git and worktrees

Inspect diffs, stage individual hunks, commit changes, manage branches, and work in parallel checkouts from **Changes** and **Worktrees**.

## Clone a repository on iPad

Choose **Projects › + › Clone Repository…**. Enter an HTTPS or SSH address, or choose **Copy from Host** for a repository that’s only on an execution host. Preview the branch, check the new folder name and destination, then choose **Clone** (**Copy** for a host). Use a new name even if an existing folder is empty.

For a host, first verify it in **Settings › Hosts**. Enter the full physical path to a checkout owned by your SSH account. The checkout needs its own `.git` directory and a checked-out local branch with commits.

This is a one-time copy of that branch’s committed history. Uncommitted changes, other branches, remotes and Git sign-ins stay on the host, and the copy doesn’t stay connected to the original. If the repository is also on a server such as GitHub, clone its URL instead so you can fetch and push. Turn on **Run on this host** to run the copy’s work there, in its own [synced copy](10-execution-hosts.md#the-synced-copy).

## Stage and commit changes

1. Open **Changes** in a Git workspace. Each modified file lists its added and removed line counts.
2. Click a file to view its diff with old and new line numbers beside every hunk line.
3. Stage the whole file or individual hunks (use **Unstage** to move staged changes back to the working tree).
4. Enter a message in the commit box below the branch controls and click **Commit**. The box appears once there's something to commit.

Choose what **Commit** includes from the menu beside the commit field (Pre remembers your choice across windows, projects and launches, on Mac and iPad):

| Commit scope | What is committed |
| --- | --- |
| **Automatic** | Staged changes if any exist; otherwise every tracked change |
| **Staged Only** | Only staged changes |
| **All Tracked Changes** | Every modified or deleted tracked file |
| **All Including New Files** | Tracked changes plus untracked files |

If the repository uses a Git filter whose program isn't installed, such as Git LFS without `git-lfs`, Pre doesn't stage, commit, discard or switch branches. Changes shows which program is missing. Install it and try again.

**Discard Changes** restores tracked files to their staged contents. Untracked files move to the Trash. If Pre can’t find or create the Trash on that volume, you can still stage untracked files, but you can’t discard them.

If the project has synced copies on hosts, discarding a file or hunk also updates each copy, including edits you brought here with **Apply Locally** or **Retrieve Changes…**. The confirmation names the hosts. If syncing is paused or a host can’t be reached, its copy updates with the next sync. To keep an edit on the host, use [**Move to** the host](#apply-locally-and-move-to-a-host) instead. A file the host changed on its own stays as it is there.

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

To review a host worktree's branch without checking it out, choose **Branch Changes** in [its section](#changes-in-a-host-worktree).

Branch Changes works the same on iPad, except that Pre doesn't read pull requests there, so the default base starts from **Settings → General → Workspace → Default Branch**.

## Drafted commit messages

When On-Device Intelligence is available and **Auto-Generate Commit Message** is enabled in Settings, Pre drafts a commit message from the included changes (your local changes, and separately prefetched [remote changes](#remote-changes)) and shows it as gray placeholder text on Mac and iPad. Click **Commit** with an empty field to use that suggestion, or click the sparkle button beside the commit options menu to insert it as editable text (or draft one on demand when auto-generation is off). Checking **Amend** fills the field with the last commit's message instead and doesn't draft a new one; unchecking it brings the earlier suggestion back. Switching branches, or anything else that changes the latest commit, turns **Amend** off; a message you edited stays. Pre never commits automatically.

## Branches and remotes

Use the branch controls at the top of **Changes** to create or switch branches, **Fetch** remote updates, **Pull** incoming commits, and **Push** local commits. To bring changes across branches, use **Merge** for a branch or **Cherry-Pick** for a single commit. If a merge would replace an ignored or untracked file on this device, such as `.env`, Pre names it and changes nothing. Move the file away, then merge again.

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

A new worktree starts with the main checkout's choice under [**Run On**](04-terminal-and-tasks.md#choose-where-work-runs), then keeps its own choice. On a host it gets its own [synced copy](10-execution-hosts.md#the-synced-copy). When you remove a worktree, Pre offers to remove that folder too. Pre keeps it if something is running in it or files were changed there.

## Resolve a conflict

Open a file under **Changes → Conflicts**, or choose the **Conflicts** view in a conflicted file's header. Each region shows Ours and Theirs, plus Base when Git includes it. Take either side or take both in order, or edit the result below. During a rebase, Ours is the rebased history and Theirs is the commit being replayed.

**Take Entire File** replaces the working copy with the selected side. Choosing a deleted side removes the file and stages its deletion. **Mark Resolved** saves your edits and stages the result. Pre asks before staging leftover marker lines. Once all files are resolved, use **Commit Merge** or **Continue** in Changes.

Git’s marker labels appear beside Ours, Base, and Theirs when available. Click a conflict heading to select its whole region in the editor. With the text selected, ⌘K includes that region in a new chat draft.

Use **Next Conflict** (⌃⌘↓) or **Previous Conflict** (⌃⌘↑) from the Go menu, command bar, or resolver arrows. Navigation wraps within the file. The counter shows your position among the remaining conflicts.

## Offline Git on iPad

Local iPad projects use embedded Git without needing a Git CLI or a server:

- **Initialize a repository** from the workspace `…` menu or the project folder's **New** menu.
- **Changes** appears in the sidebar once a project is a Git repository, with the same layout as on the Mac: **Working Changes** (including [remote changes](#remote-changes) when a host has a synced copy) or **Branch Changes**, and Commit History beside or below them. Drag the divider to resize, or tap the clock button to hide history. Touch and hold (or secondary-click) any change or commit row for **Open**, **Open in Pane**, **Open to the Right**, staging/discarding, **Open File**, **Open File in Background**, **Open Folder**, **Copy Commit Hash**, **Undo Commit** and **Amend…** (on the latest commit), **Revert to This Commit**, and **New Branch from Commit…**. Leaving a project clears its draft commit message, **Amend**, **Sign Off** and **Skip Hooks**; the commit scope stays.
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

## Remote Changes

The **Changes** sidebar badge adds local changes to the files available to retrieve from each host. On Mac and iPad, the count updates after a terminal command or task in the synced copy, while the host is connected or a terminal in its synced copy is open. After a remote commit syncs back, the badge and the title bar host menu show what remains.

Once a project has a [synced copy](10-execution-hosts.md#the-synced-copy) on a host, **Working Changes** shows a **Remote** section below your local changes, on Mac and iPad. It lists the text files changed on the host, with line counts, and below them the files Pre can't show or apply here, such as binary files. With several hosts, pick one from the host menu in the section header.

- Click or tap a remote file to open its diff as a popup, or in a blank or provisional pane in a split layout. On Mac, **⌥-click** opens it in a pane and **⌘-click** in a split to the right. Right-click or touch and hold for **Open as Popup**, **Open in Pane** or **Open to the Right**. Viewing the diff leaves your local file untouched. When **Settings → Hosts → Prefetch Remote Changes** is enabled (the default), Pre silently fetches eligible changed text files from connected hosts into memory once remote work settles—up to the configured file and size limits (default: 300 files, 16 MB)—without touching your local folder. That speeds up opening diffs, and lets the on-device model pre-draft a commit message in the background. Background prefetch pauses while a chat or task is running on that host, skips constrained networks and Low Power Mode, and drops cached contents if memory runs low.
- Choose **+** (**Apply Locally**) beside a remote file, or **Apply All Locally** in the section header, to merge changes into your local files. See [Apply locally and move to a host](#apply-locally-and-move-to-a-host).
- For saved run results or **Replace with Local…**, open the **…** menu in the section header and choose **Retrieve Changes…**.

### A commit box for each place

**Local**, **Remote** and each [host worktree](#changes-in-a-host-worktree) have their own commit box under their header, shown only while there's something to commit there. Each box has its own message and options, and commits only its place:

| Section | What Commit does |
| --- | --- |
| **Local** | Commits here, with your staging as usual |
| **Remote** | [Commits every file listed on the host](#commit-on-the-host) and brings the commit to the branch checked out here |
| Worktree | Commits every file listed to the worktree's own branch |

**⌘Return** commits the box you're typing in. Otherwise it commits **Local**, or **Remote** when there's nothing to commit here. **Commit & Push** is in the **…** menu of **Local** and **Remote**.

If a remote file changed on the host after you looked at it, Pre commits nothing and refreshes the list. The list refreshes after a sync, a chat reply, a task, or a command in a Pre terminal on that host. Use the refresh button in the section header after a background job, a save in an editor that is still open in the terminal, or edits made outside Pre.

### Commit on the host

**Commit** under **Remote** commits the host's changes in the synced copy, then moves your branch here to the new commit. This works the same on Mac and iPad, for files of any type and size.

- The commit has your Git name and email, and **Sign Off** and **Skip Hooks** apply. The hooks set up on the host run, also when you commit from iPad. If only this device has hooks, Pre says so before committing. **Cancel Commit** stops a hook that takes too long.
- If signing is on (`commit.gpgsign`) on your Mac, Pre signs the commit there before your branch moves, so your key never goes to the host. The iPad can't sign.
- If a hook stops the commit, its output appears below the commit box under **Remote** until you commit again or choose **Dismiss**, and your edits stay on the host. If you switched to another host meanwhile, the error appears at the top of **Changes** instead.

If the connection drops, the commit comes here when the host connects again. Until it's here, **Remote** shows it, syncing waits, and nothing on this device changes. If it can't come here, Pre says why:

- **Another branch, staged changes, a file in the way or a signing problem**: fix it, then choose **Try Again**.
- **You committed here in the meantime**: choose **Undo Commit**, which keeps the files on the host. After the next sync, commit again.
- **A hook added files you didn't choose**: Pre names them and leaves the commit on the host. Choose **Undo Commit**, check the files, then commit again.

#### With uncommitted changes on this device

**Commit** under **Remote** decides for each file, starting from the version last synced:

- **Edited only here**: left out. It stays uncommitted here and on the host. Hooks that check the whole folder still see it.
- **Edited on the host after your edit synced**: committed with both edits. The file is marked **Includes your edits** under **Remote**.
- **Your synced edit undone on the host**: undone here too. For example, a new file renamed there gets its new name here.
- **Edited here again since the sync**: the commit has the host's version, and your newer edit is merged into the file here and stays uncommitted. If both changed the same lines, or it isn't a text file of up to 1 MB, Pre stops and names the file.

Pre checks for such conflicts before committing. Settle one with [**Apply Locally**](#apply-locally-and-move-to-a-host) or **Retrieve Changes…**, then commit again. If you edit a file while the commit is being made and it conflicts, the commit waits on the host and your files and branch stay as they are. Change the file here and choose **Try Again**, or choose **Undo Commit**.

Commit or unstage staged changes first, so a host commit can't lose what you staged. Save unsaved edits to files in the commit too.

Switching branches, **Pull**, **Undo** and other actions that move the branch are unavailable while Pre commits. Files that use Git LFS or another Git filter can't be committed on the host.

### Bring commits made on the host

When an agent or a command in a terminal commits in the synced copy, syncing pauses and your branch here stays where it is. If those commits directly follow your latest commit, choose **Bring Commits Here** under **Remote**, or in the location button's menu.

Your branch moves to the latest of those commits and syncing goes on. The commits stay exactly as they were made, so Pre doesn't sign them. Uncommitted edits stay uncommitted on both sides, and edits here to a file in those commits are merged into it. If only part of a file was committed there, your edits that were left out stay in the file here.

If they can't come here, Pre says why and nothing on this device changes:

- **You edited the same lines here**: undo or move those edits, then try again.
- **Staged changes here**: unstage them first. Committing them would make the histories diverge.
- **You committed here too, or the host switched branches or has a merge or rebase in progress**: the button goes away. Settle it in a terminal there, or [replace the host's copy](10-execution-hosts.md#files-changed-on-the-host).

### Changes in a host worktree

Each [worktree on a host](10-execution-hosts.md#worktrees-on-a-host) with uncommitted changes or unmerged commits has its own section in **Working Changes**, named after its branch and host. Click or tap a file to see its diff.

Enter a message in the commit box under the section's header and choose **Commit** to commit all its files to the worktree's branch, on the host. The commit has your Git name and email. It isn't signed.

Git hooks that are active in the worktree run as they do for `git commit` there, with your account's tools on the host. Pre never turns hooks on. To commit without `pre-commit` and `commit-msg`, turn on **Skip Hooks** in the menu beside the message, as for local commits.

- **A hook stops the commit.** Its output appears below the commit box, and your message stays. Files the hook changed or staged are kept and the list refreshes, with a checkmark on staged files. Check them, then choose **Commit** again.
- **A hook takes too long.** Choose **Cancel Commit**. If the commit was already made, it stays.
- **A hook changes files after the commit.** They stay in the list as uncommitted changes.
- **A hook adds files you didn't choose.** Pre names them. **Undo Commit** takes the commit back and keeps every edit, so you can check the files and commit again. **Keep Commit** accepts it. Until you choose, the commit doesn't come to this device and you can't merge the worktree.

If someone switched branches or detached HEAD in a terminal there, the section says so. You can't commit, and new commits don't come to this device, until you switch back to the worktree's branch.

#### Get its commits on this device

To switch worktrees, use the location menu. If you pick a host worktree’s name in the branch menu, **Use Host Worktree** sends new chats, tasks and terminals there and leaves your local checkout alone. **Check Out on This Device** switches the local checkout. Commits made there can diverge from the host.

Pre keeps a local branch with the same name in step with the worktree's commits. It appears with the first commit, and you can merge, push or check it out like any other branch. Pre updates it after you commit, when a reply, task or terminal command there ends, when the host reconnects, and when you refresh the section. It never switches your branch, changes your files or pushes. Uncommitted changes stay on the host.

The section shows how many commits aren't merged yet and whether they're all **On this device**. Choose **Branch Changes** there to review everything committed since the worktree left its base branch. **Show Current Branch** goes back to your own branch.

Pre only adds new commits to the end of the local branch. It leaves the branch alone, and the section says why, when:

- **It's checked out here.** Switch to another branch.
- **Its history was rewritten on the host.** [**Merge**](#merge-a-host-worktree) offers to update it. You can also rename the local branch, then choose **Bring Branch Back**.
- **It has commits of its own or Pre isn’t tracking it.** Choose **Merge into** the base branch. If the host has all the commits, choose **Reconnect and Continue**. Otherwise, **Combine and Continue** sends the local commits to the host and merges both histories in the existing worktree. Resolve any conflicts there. Pre asks again before merging into the base branch. Cancelling that final merge leaves the combined commits on the worktree branch.
- **You deleted or renamed it.** Choose **Bring Branch Back** to create it again.

#### Merge a host worktree

Choose **Merge into** the branch the worktree started from, for example **Merge into main…**. **Merge and Delete…** also deletes the worktree and its branch, on the host and on this device, once everything is merged.

Pre asks before each step it needs:

1. Commit the worktree's uncommitted changes.
2. Switch to the target branch, if it isn't checked out on this device.
3. Merge. Pre checks for conflicts on the host first, without changing anything, and shows the result.

The merge happens on this device and isn't pushed. If either branch gets a new commit while the question is open, Pre checks again. If your uncommitted edits are in the way, Pre names the files and changes nothing.

An open terminal or anything else running in the worktree blocks deleting, so Pre offers to merge without it. If the connection drops after the merge, the worktree stays on the host; delete it later from **Worktrees** in the location button's menu.

To bring the target's latest commits into the worktree without finishing it, choose **Update from main** in the **…** menu.

#### Resolve a worktree's conflicts

When there are conflicts, Pre lists the files. **Resolve with Chat** merges the target branch into the worktree on the host and opens a new chat there, with a prompt for you to read and send. You can also resolve the files in a terminal there.

A text file counts as resolved once its conflict markers are gone. Stage a binary file, or one that a side deleted, with `git add` or `git rm`. When nothing is left, choose **Commit** in the section, then merge again.

**Cancel Merge…** puts the worktree back to its last commit and drops what was done to resolve the conflicts.

Checking for conflicts needs Git 2.38 or later on the host.

The **…** menu has [**Clean Folder…** and **Delete Worktree…**](10-execution-hosts.md#delete-or-clean-a-worktree). Files opened from a worktree are read only and have no **Apply Locally**.

### Local and remote versions

When a file is different on a host, the view buttons in its pane header end in **Local** and **Remote**.

- **Remote** shows the host's version, read only. The buttons before it switch between the file, its changes and, for formats Pre can preview, a preview. An HTML preview uses the images, styles and scripts on this device, so retrieve those too if they changed.
- **Apply Locally** merges the host's changes into your local file. The refresh button checks the host again.
- **Local** goes back to your file. Pre switches to it by itself once the versions no longer differ.

A file link in a [chat on a host](08-chats.md#chat-on-a-host) opens the remote version, at the linked line, when the file may differ. So does a path in a [host terminal](04-terminal-and-tasks.md#terminals-on-a-host). That includes files that aren't here:

- **In the synced copy**, such as a new file or a build log that Git ignores.
- **Anywhere else on the host** that your account there can read, such as `/var/log/app.log` or `~/notes.txt`. These have no local version, so there is no **Changes** view or **Apply Locally**.

Pre reads such a file when you open it and when you click refresh. It shows the first 1 MB of a larger text file and keeps the text in memory only.

Images, PDFs and other [files with a preview](02-editing.md#file-previews) open as a preview, up to 50 MB. Pre downloads a temporary copy and deletes it when it's no longer needed. Pre can't show folders or other files that aren't text.

### Apply locally and move to a host

**+** brings a remote file up into your local changes, and **−** moves a local change back under **Remote**.

- **Apply Locally** (**+** on a remote file) merges the host's version with your local file, which then appears under **Unstaged** or **Untracked**. If both sides changed the same lines, Pre asks before replacing your version. If you save another edit while the prompt is open, Pre stops and keeps your new edit. Choose **Apply Locally** again to review it. **Apply All Locally** leaves files with conflicts on the host.
- **Move to** the host (**−** on any unstaged or untracked file) leaves the edit only on the host. Your local file goes back to the last commit, and an untracked file is removed from this device. Moving an untracked file sends it once and keeps your existing sync choice for that path.

After **Apply Locally**, **Remote** keeps the source host selected for **Move to**, even if another host still has changes. To switch hosts, use the menu in the **Remote** header.

After a move to the host, the host has the only copy of that edit. Removing the synced copy deletes it.

Pre applies or moves a file only after checking that the host has the same version. Your file stays as it is if the host can't be reached, syncing is paused, or a chat that edits without asking is replying there. Save, unstage or resolve a file before moving it. Binary files, links and files larger than 1 MB can't be moved to a host.

## Retrieve Changes

Edits made in a host's [synced copy](10-execution-hosts.md#the-synced-copy) stay there until you bring them here. Click the location button in the title bar (on iPad, in the toolbar) and choose **Retrieve Changes…**. When no changes are known, it's under **Synced Copy**. The menu counts only files eligible for retrieval at the last sync. An orange dot appears only when syncing is paused by changes on the host, such as a branch switch. Open **Retrieve Changes…** to see omitted paths under **Omitted files**.

Choose a finished run for its saved result, or **Current files** to include later edits. Review the text diffs, select files and choose **Apply Selected**. **Select All** leaves files that would discard your local edits for you to select individually. Cancel leaves your files alone. A rename appears as a deletion and an addition. Select both to move the file. A script can show **Make executable** or **Remove execute permission** even if its text hasn’t changed.

Pre merges independent edits and leaves conflicts and unsaved files alone. Save or resolve them locally and retrieve again. You can also select a conflicting file to take the host's version and discard yours. Files you retrieve count as synced. If the preview goes stale, reopen it. Pre remembers accepted versions on this device, so you can return for other files and newer edits. To discard edits on the host instead, choose **Replace with Local…**. Staging, commits and pushes stay local.

Private paths (such as `.ssh`), links, Git LFS pointers, binary files and files larger than 1 MB are omitted. One retrieval holds up to 500 files and 16 MB, counting each file before and after its change. **Omitted files** gives the reason for each.

If some are over the limit for one retrieval, apply the others, sync, then retrieve again.

Check generated files before selecting them.
