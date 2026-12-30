# Execution hosts

An execution host is a Mac or Linux computer you reach over SSH where Pre can run work. Your files stay on this Mac. Outside the synced copy, Pre never edits or browses the host's files; it only reads [a file you open](05-git.md#local-and-remote-versions) from a link. **Settings → Hosts** is where you add, connect, disconnect and remove hosts. Each workspace picks where its tasks, terminals and new chats run with the [location button](04-terminal-and-tasks.md#choose-where-work-runs) in its title bar. Hosts belong to this Mac, so they work with no folder open.

## Add a host

- **Add SSH Alias** lists the hosts in `~/.ssh/config` (and the files it includes). Pre uses that configuration: host name, user, port, keys, the SSH agent and jump hosts. Pre doesn't use shared SSH connections (`ControlMaster`), so a host that needs one to get past two-factor sign-in can't be used yet.
- **Add Manually…** asks for a user, host, port and private key. A manual host reads no SSH configuration and uses only that key.

Pre never asks for a password or passphrase. Use a key that's in the SSH agent or has no passphrase.

## Connect to a host

Pre connects when a workspace needs the host. To check a host yourself, click **Connect** in its section. Pre installs the matching Pre Server in `~/.pre/server` on the host the first time, and shows:

- **Reaches**: the user, host name and port the address resolves to, and any jump host.
- **Host key**: the fingerprints Pre checks the host against.
- **Pre Server**: its version, platform, release and what it can run.

Connecting doesn't change where anything runs. To run work on the host, choose it under [**Run On**](04-terminal-and-tasks.md#choose-where-work-runs). [Chats there](08-chats.md#chat-on-a-host) use the agent CLIs installed on the host and their sign-ins. To work on a host yourself, open a [terminal there](04-terminal-and-tasks.md#terminals-on-a-host).

**Disconnect** closes the connection; tasks, terminals and chat replies keep running on the host. **Remove** takes the host off this Mac’s list and leaves its files alone. A workspace that used it asks you to choose again and never switches by itself.

## Host keys

Pre refuses a host whose key it can't verify. If the key isn't in your known hosts yet, click **Show Host Key…**, compare the fingerprint with the host's own key, then click **Trust and Connect**. Pre remembers it in its own known-hosts file and doesn't change `~/.ssh` itself.

If the key changed, Pre won't connect. If you know the host was reinstalled:

- For a key you trusted in Pre, click **Forget Trusted Key**. Pre then shows the new key to check and trust.
- For a key in your own known hosts, remove it (for example `ssh-keygen -R host`) and click **Retry**.

Jump hosts (`ProxyJump`) are checked by your own SSH configuration, which may add their keys to `~/.ssh/known_hosts`. The host you connect to is always checked by Pre.

## Connection problems

- Lost connections and unreachable hosts are retried automatically, waiting a little longer each time, and at once when the Mac wakes or the network returns. **Cancel** stops trying; **Retry Now** skips the wait.
- After you update Pre, running tasks and open terminals on the host usually stay available: Pre keeps using the older Pre Server while it's busy and replaces it once it's idle.
- If the older Pre Server is too different to use, Pre leaves it alone and says what it's doing. Finish that work, then click **Retry**, or choose **Stop Everything and Update…** (not offered during a file transfer). After you confirm, it ends every Pre task, terminal and chat on that host, including ones started from your other devices, discards their unread results, disconnects any other copy of Pre using the host, and connects. Pre never stops work without asking.
- A connected copy that hasn't been heard from for about 45 seconds (an iPad in the background, or one whose network dropped) no longer counts as busy. When it comes back it reconnects, and says so if the other version is now in use.
- An idle older Pre Server is replaced automatically.
- If installing Pre Server on the host doesn't finish in time (a slow connection), Pre stops instead of sending it again. Click **Retry** when the connection is better.

Losing a connection never affects editing.

## Worktrees on a host

A worktree is a separate folder on the host with its own branch. Use one to let an agent or a build work without touching the synced copy or your files here.

Click the location button, choose the host if needed, and choose **New Worktree**. Pre makes a worktree on a new branch with a short name, starting at your latest commit, and switches **Run On** to it. New tasks, terminals and chats run there, and the button shows the host and branch, such as **nuc · quiet-harbor**. Work you already started stays where it is.

To name it yourself, choose **Worktrees › New Worktree with Name…** instead. If the name can't be used, Pre says why and asks again.

- **Only commits are sent**: your branch's latest commit and its history. Uncommitted edits stay here, and Pre says so when you have any. Later saves and commits here don't reach the worktree either.
- **On a host this workspace hasn't used**, Pre asks to send its commits and where to keep its folders. This doesn't approve the synced copy, which still asks on first use.
- The item is dimmed, with the reason, when there's no commit or no branch is checked out.

To switch, choose a branch or the host's synced copy under **Run On**.

Review and commit a worktree's changes in [**Changes**](05-git.md#changes-in-a-host-worktree). Its commits [come back as a local branch](05-git.md#get-its-commits-on-this-device) with the same name. When it's done, [merge and delete it](05-git.md#merge-a-host-worktree) there.

### Delete or clean a worktree

Choose **Worktrees** in the location button's menu, then the branch:

- **Delete Worktree…** deletes the worktree and its branch on the host. Stop its tasks, terminals and replies first. If it has uncommitted changes, commits or Pre's own files, or it's on another branch, Pre says so and asks again. Commits already on this device stay here. Pre says whether the local branch is merged, and **Delete with Local Branch** deletes that too. If the local branch couldn't be updated to include them, Pre keeps them in another local branch, such as `quiet-harbor-2`. If you were running there, **Run On** goes back to the synced copy.
- **Clean Folder…** deletes the files Git ignores, such as build output, dependencies and `.env`. Use it when a build seems to pick up old files.

After a delete, Pre keeps the folder with its ignored files so the next worktree builds faster, but removes likely secrets such as `.env`. Files inside a wholly ignored folder, such as `node_modules` or `.venv`, stay. Pre keeps up to two such folders per workspace and host. **Remove Idle Folders…** deletes them.

## On iPad

Tap **Hosts…** in **Home** or **Workspace (⋯)**, or **Manage Hosts…** in the location button’s menu, to open **Settings → Hosts**. You don’t need an open project. Execution hosts on iPad work the same way, with these differences from the Mac:

- **This iPad's SSH Key** is made on the iPad the first time you open **Settings → Hosts**, below the host list, and stays in its Keychain; it is never copied, synced or backed up to another device. Tap **Copy Public Key** and add the line to `~/.ssh/authorized_keys` on each host, for example from a Mac:

  ```
  ssh host 'cat >> ~/.ssh/authorized_keys' <<< 'ssh-ed25519 AAAA… pre-ipad'
  ```

- **Add Host…** asks for a host, user and port. The iPad has no SSH configuration, agent or jump hosts, so a Mac's SSH aliases don't carry over; enter the host name or address the alias points to (`ssh -G alias` on the Mac shows it). A host behind a jump host can't be reached from the iPad yet.
- Host keys are checked only against the keys you trusted on the iPad. The first connection shows **Show Host Key…** and **Trust and Connect**, as on the Mac. If the host sends no key within 10 seconds, tap **Show Host Key…** to retry. Closing Settings cancels the lookup.
- The host must offer an Ed25519 or ECDSA host key and AES-GCM encryption, which current OpenSSH servers do by default. RSA keys aren't supported on iPad.
- Adding or connecting to a host doesn’t choose it. Each project has its own choice, made with the [location button](04-terminal-and-tasks.md#choose-a-host-on-ipad) in its toolbar. The iPad has no local execution.
- Connections retry when Pre comes back to the foreground. Terminals detach while Pre is in the background and reattach when you return.

## The synced copy

Syncing goes one way, from this device to the host. To bring host edits back, [commit them on the host](05-git.md#commit-on-the-host) from **Changes**, or use [**Remote Changes**](05-git.md#remote-changes) or [**Retrieve Changes…**](05-git.md#retrieve-changes) to get only the files.

Each workspace gets a synced copy on each host it uses: one folder there that follows your files. Tasks, terminals and chats there share it, except those in a [worktree](#worktrees-on-a-host). Pre brings it up to date as you save while connected (combining rapid saves, waiting quietly while offline and sending the current state once on reconnect; on the Mac, saving connects to the workspace's host if needed), before each task and each chat message, when you open a terminal, and when you choose **Synced Copy → Update Synced Copy** in the location button’s menu. It updates files under shells that are already open, writes only what differs and leaves ignored files such as build caches alone. If another Git command holds a lock in the synced copy, Pre retries briefly and marks sync pending under **Synced Copy** if it is still busy.

While a chat that can edit without asking (**Accept Edits**, **Auto** or **Full Access**) is replying, updates to the folder wait until its reply ends. A task, terminal or chat you start meanwhile uses the folder as it is and says so.

The first time, Pre shows what goes to that host and asks. After that it doesn't ask again for this workspace and host.

### Pause syncing on iPad

Turn on **Synced Copy → Pause Syncing** in the location button’s menu to keep saves on the iPad, for example while a build is using the folder. It applies to this project on this host until you turn it off, and then Pre sends your files as they are. Tasks, new terminals and **Update Synced Copy** still update the folder while syncing is paused.

### Choose where synced copies go

The first time you sync to a host, Pre asks where to keep synced copies there, for example `~/synced`, where `~` is your home folder on that host. If another host already has a location, Pre fills it in as a suggestion. Each project gets its own folder inside: `~/synced/app`. A worktree's folder also starts with the project's name, such as `~/synced/app-topic`. You can change this project's **Folder name** in the same question.

To change a host's location, edit **Synced copies** under that host in **Settings → Hosts**. Projects you already sync stay where they are until you [move them](#move-the-synced-copy).

For later projects on that host the question shows the folder Pre will use. Edit it to put that project somewhere else.

**Use a folder that's only for syncing, not one that holds an existing workspace.** Pre keeps it matching your files. It refuses a folder that already has files in it, or one inside a Git repository, and suggests a free name such as `~/synced/app-2`.

### Files changed on the host

Changes made on the host never come back by themselves, and Pre never writes over them without asking.

- **Changed only on the host**: the file stays as it is there, staged or not, while your other files sync. The location button’s menu shows how many the last sync found, as **Retrieve 3 Changed Files…**.
- **Changed here and on the host**: neither version is replaced. A terminal says so when it opens. A task asks first: run with the host's versions, or select files to replace. If you commit or switch branches here before you settle it, the whole folder waits.
- **Commits made on the host** by an agent or in a terminal: nothing syncs until you choose **Bring Commits Here** in **Changes** or the location button’s menu. It's offered when they directly follow your latest commit (see [Bring commits made on the host](05-git.md#bring-commits-made-on-the-host)).
- **Diverged commits, a branch switch or an unfinished merge on the host**: nothing syncs until you settle it there or replace the host's copy.
- **A commit you made from Changes**: nothing syncs until it's on this device or you undo it. That usually takes a moment.

To settle them:

- **Commit** (or **Commit Host Changes**) in **Changes** commits them there and brings the commit here (see [Commit on the host](05-git.md#commit-on-the-host)).
- **Bring Commits Here** moves your branch to commits already made there, without replacing anything on the host.
- **Apply Locally** under **Remote** in **Changes** merges one file or all of them into your local files (see [Apply locally and move to a host](05-git.md#apply-locally-and-move-to-a-host)).
- **Retrieve Changes…** brings the host's versions here (see [Retrieve Changes](05-git.md#retrieve-changes)). Those files then count as synced. Under **Settings → Hosts → Remote Changes**, **Prefetch Remote Changes** (enabled by default, up to 300 files and 16 MB) keeps changed text files ready in memory once remote work settles so diffs and drafted commit messages are ready without modifying your local folder.
- **Replace with Local…** in the Retrieve Changes sheet lists the files changed on the host. **Replace with Local** there discards the host's version of the selected files. A file that isn't on this device is deleted there.
- **Replace Synced Copy with Local** discards all the host's edits, new files and unbranched commits. Ignored files stay, except where this device sends a file with the same path.

A terminal still opens while sync is paused, in the folder as it is.

### What is sent

Approving sync for a workspace and host covers its synced copy. A [worktree](#worktrees-on-a-host) gets commits only.

- **Git history** includes all commits reachable from HEAD, including unpushed commits and files deleted later. The host receives any secrets in that history without a separate prompt.
- **Tracked changes and staged files** sync automatically. Staging a skipped file such as `.env` includes it in the next transfer.
- **Unsaved edits**: only when you choose them for a run. Saving other files in the background leaves an uploaded unsaved buffer alone on the host, even after you reopen Pre. Saving that file, or the next **Update Synced Copy** or run without unsaved edits, updates it to the saved version if the host still matches.
- **Untracked files** wait for your choice. A task asks before it starts. **Select All** leaves likely secrets such as `.env` and `*.pem` for you to select individually. Allowed files keep syncing as they change. To allow a skipped file later, open **Files Not Sent…** under **Synced Copy** in the location button’s menu.

If an outgoing commit contains a `.pre` file, Pre blocks the transfer and shows the path and commit. Deleting the file in a later commit still leaves it in history.

Pre excludes ignored untracked files, the `.pre` folder, local Git configuration and saved Git credentials. A link is sent as a link. Your branches, index, remotes and files don't change; sent versions are kept under private `refs/pre/snapshots/` refs that branch lists and pushes ignore.

If the folder isn't a Git repository yet, Pre offers **Initialize Git**. That only runs `git init`: nothing is committed, and a repository with no commits can be sent as it is.

Pre refuses, with the reason, a repository it can't send faithfully: unresolved conflicts, a merge or rebase in progress, submodules, a shallow or partial clone, or SHA-256 object names.

### On the host

- `~/synced/app/` is the synced copy, in the place you chose. It stays until you remove it.
- `~/synced/app-worktrees/` holds this workspace's [worktrees](#worktrees-on-a-host).
- `~/.pre/projects/` holds the Git data behind them. Leave it alone. A version nothing uses is removed after a week.

The folder is a detached, locked checkout, so your branch names stay free. If you delete the synced copy, the next sync makes it again.

### Move the synced copy

Choose **Synced Copy → Move Synced Copy…** in the location button’s menu, enter the new folder and choose **Move**. Pre suggests a place in the host's current **Synced copies** location. Everything in the folder goes along, including edits made on the host and build caches, and nothing is sent again. Some build tools remember full paths and may need a clean build afterwards.

Stop the folder's tasks and close its terminals first. The new place must be on the same disk. To use another disk, [retrieve any changes](05-git.md#retrieve-changes) you want to keep, remove the synced copy and sync again.

### Remove the synced copy

Choose **Synced Copy → Remove Synced Copy…** in the location button’s menu. Pre deletes the folder on the host after you confirm, and warns you if files were changed there. Your files here don't change.

A folder in use can't be removed. Stop its tasks and close its terminals first. The next task, terminal or chat asks where to put the folder and makes it again, without the build caches.
