# Execution hosts

An execution host is a Mac or Linux computer you reach over SSH where Pre can run work. Your files stay on this Mac; Pre never browses or edits the host's files. Manage hosts in **Settings → Hosts**. Hosts belong to this Mac, so they work with no folder open.

## Add a host

- **Add SSH Alias** lists the hosts in `~/.ssh/config` (and the files it includes). Pre uses that configuration: host name, user, port, keys, the SSH agent and jump hosts. Pre doesn't use shared SSH connections (`ControlMaster`), so a host that needs one to get past two-factor sign-in can't be used yet.
- **Add Manually…** asks for a user, host, port and private key. A manual host reads no SSH configuration and uses only that key.

Pre never asks for a password or passphrase. Use a key that's in the SSH agent or has no passphrase.

## Choose where to run

Pick a host under **Run on**. Pre connects (and reconnects when it next opens), installs the matching Pre Server in `~/.pre/server` on the host the first time, and shows:

- **Reaches**: the user, host name and port the address resolves to, and any jump host.
- **Host key**: the fingerprints Pre checks the host against.
- **Pre Server**: its version, platform, release and what it can run.

Choosing **This Mac** disconnects the previous host. Chats still run on this Mac for now. To work on a host yourself, open a [terminal there](04-terminal-and-tasks.md#terminals-in-a-worktree-or-on-a-host). Each workspace picks where its tasks and terminals run under **Workspace → Run on** (see [Where tasks and terminals run](04-terminal-and-tasks.md#where-tasks-and-terminals-run)).

## Host keys

Pre refuses a host whose key it can't verify. If the key isn't in your known hosts yet, click **Show Host Key…**, compare the fingerprint with the host's own key, then click **Trust and Connect**. Pre remembers it in its own known-hosts file and doesn't change `~/.ssh` itself.

If the key changed, Pre won't connect. If you know the host was reinstalled:

- For a key you trusted in Pre, click **Forget Trusted Key**. Pre then shows the new key to check and trust.
- For a key in your own known hosts, remove it (for example `ssh-keygen -R host`) and click **Retry**.

Jump hosts (`ProxyJump`) are checked by your own SSH configuration, which may add their keys to `~/.ssh/known_hosts`. The host you connect to is always checked by Pre.

## Connection problems

- Lost connections and unreachable hosts are retried automatically, waiting a little longer each time, and at once when the Mac wakes or the network returns. **Cancel** stops trying; **Retry Now** skips the wait.
- If another version of Pre Server is busy on the host (for example another copy of Pre still connected or running work), Pre leaves it alone and says what it's doing. Finish that work or disconnect the other copy, then click **Retry**. Pre never stops work to upgrade.
- A connected copy that hasn't been heard from for about 45 seconds (an iPad in the background, or one whose network dropped) no longer counts as busy. When it comes back it reconnects, and says so if the other version is now in use.
- An idle older Pre Server is replaced automatically.
- If installing Pre Server on the host doesn't finish in time (a slow connection), Pre stops instead of sending it again. Click **Retry** when the connection is better.

Losing a connection never affects editing.

## On iPad

Tap **Hosts** (the server icon above the project list). Execution hosts on iPad work the same way, with these differences from the Mac:

- **This iPad's SSH Key** is made on the iPad the first time you open Hosts and stays in its Keychain; it is never copied, synced or backed up to another device. Tap **Copy Public Key** and add the line to `~/.ssh/authorized_keys` on each host, for example from a Mac:

  ```
  ssh host 'cat >> ~/.ssh/authorized_keys' <<< 'ssh-ed25519 AAAA… pre-ipad'
  ```

- **Add Host…** asks for a host, user and port. The iPad has no SSH configuration, agent or jump hosts, so a Mac's SSH aliases don't carry over; enter the host name or address the alias points to (`ssh -G alias` on the Mac shows it). A host behind a jump host can't be reached from the iPad yet.
- Host keys are checked only against the keys you trusted on the iPad. The first connection shows **Show Host Key…** and **Trust and Connect**, as on the Mac. If the host sends no key within 10 seconds, tap **Show Host Key…** to retry. Closing Hosts cancels the lookup.
- The host must offer an Ed25519 or ECDSA host key and AES-GCM encryption, which current OpenSSH servers do by default. RSA keys aren't supported on iPad.
- **Run on** starts at **None**: the iPad has no local execution. Tasks run on the host you choose here (see [Tasks on iPad](04-terminal-and-tasks.md#tasks-on-ipad)).
- Connections retry when Pre comes back to the foreground. Terminals detach while Pre is in the background and reattach when you return.

## The synced folder

Each workspace gets one folder per host that follows your files. Tasks and terminals there share it. Pre brings it up to date as you save while connected (combining rapid saves, waiting quietly while offline and sending the current state once on reconnect; on the Mac, saving connects to the workspace's **Run on** host if needed), before each task, when you open a terminal, and when you choose **Sync Now** in the title bar's host menu (on iPad, **Workspace (⋯)**). It updates files under shells that are already open, writes only what differs and leaves ignored files such as build caches alone. If another Git command holds a lock in the synced folder, Pre retries briefly and marks sync pending in the host menu if it is still busy.

The first time, Pre shows what goes to that host and asks. After that it doesn't ask again for this workspace and host.

### Files changed on the host

Changes made on the host never come back by themselves, and Pre never writes over them without asking.

- **Changed only on the host**: the file stays as it is there, staged or not, while your other files sync. The host menu shows how many there are. Click it to list them.
- **Changed here and on the host**: neither version is replaced. A terminal says so when it opens. A task asks first: run with the host's versions, or select files to replace. If you commit or switch branches here before you settle it, the whole folder waits.
- **A commit, branch switch or unfinished merge on the host**: nothing syncs until you replace the host's copy.

To settle them:

- **Retrieve Changes…** brings the host's versions here (see [Retrieve Changes](05-git.md#retrieve-changes)). Those files then count as synced.
- **Replace with Local** discards the host's version of the selected files. A file that isn't on this device is deleted there.
- **Replace Host Copy with Local** discards all the host's edits, new files and unbranched commits. Ignored files stay, except where this device sends a file with the same path.

A terminal still opens while sync is paused, in the folder as it is.

### What is sent

Approving sync for a workspace and host covers the synced folder and new remote worktrees.

- **Git history** includes all commits reachable from HEAD, including unpushed commits and files deleted later. The host receives any secrets in that history without a separate prompt.
- **Tracked changes and staged files** sync automatically. Staging a skipped file such as `.env` includes it in the next transfer.
- **Unsaved edits**: only when you choose them for a run. Saving other files in the background leaves an uploaded unsaved buffer alone on the host, even after you reopen Pre. Saving that file, or the next **Sync Now** or run without unsaved edits, updates it to the saved version if the host still matches.
- **Untracked files** wait for your choice. A task asks before it starts. **Select All** leaves likely secrets such as `.env` and `*.pem` for you to select individually. Allowed files keep syncing as they change. To allow a skipped file later, open **Files Not Sent…** in the host menu.

If an outgoing commit contains a `.pre` file, Pre blocks the transfer and shows the path and commit. Deleting the file in a later commit still leaves it in history.

Pre excludes ignored untracked files, the `.pre` folder, local Git configuration and saved Git credentials. A link is sent as a link. Your branches, index, remotes and files don't change; sent versions are kept under private `refs/pre/snapshots/` refs that branch lists and pushes ignore.

In **Prototype → Localhost Run Proof**, choose **Disconnect** to leave the fixture running. **Reattach** picks up after the last output you saw and checks the run’s status. The log warns you if older output expired. When the run finishes, choose **Retrieve Result** to review it.

If the folder isn't a Git repository yet, Pre offers **Initialize Git**. That only runs `git init`: nothing is committed, and a repository with no commits can be sent as it is.

Pre refuses, with the reason, a repository it can't send faithfully: unresolved conflicts, a merge or rebase in progress, submodules, a shallow or partial clone, or SHA-256 object names.

### On the host

The first transfer makes an ordinary checkout of the project in `~/Pre Workspaces/<project>/` on your branch. Use it on the host as you like: later transfers never change its branch or files. Its `.pre/execution.json` holds host-only details and stays out of Git. The synced folder and each new worktree are separate from it, in `~/Pre Workspaces/<project>-worktrees/.pre/<id>/`, detached and locked. The synced folder stays until you remove it. A worktree nothing has run in or changed is removed after a day, and a version no worktree or result uses after a week. Pre finds the checkout again through `~/.pre/workspaces.json`, even after the host restarts. If you delete or move the checkout, the next transfer makes a new one (named `<project> 2` while the old `<project>-worktrees` folder is still there); a moved folder is left as it is. If you replace it with a different repository, Pre stops instead: put the original back, or remove its entry from `~/.pre/workspaces.json`.

### Work with the copies

On the Mac, open **Worktrees**, expand **Execution Worktrees** and click **Show** beside the host. On iPad, choose **Workspace (⋯) → Host Worktrees…**. The list includes the **Synced Folder**. You can open a terminal in a copy, copy its remote path, keep it, turn it into a regular worktree on the host, or remove it (see [Execution worktrees](05-git.md#execution-worktrees)).

At the host's own terminal, use `~/.pre/server/pre-server`:

```
~/.pre/server/pre-server worktrees              # every copy, its state and its runs
~/.pre/server/pre-server path <id>              # its folder
~/.pre/server/pre-server shell <id>             # a shell in it
~/.pre/server/pre-server open <id> [app]        # open it in an app (Mac hosts)
~/.pre/server/pre-server keep <id>
~/.pre/server/pre-server release <id>
~/.pre/server/pre-server promote <id> <branch>  # make it an ordinary worktree
~/.pre/server/pre-server remove <id> [--discard-changes]
~/.pre/server/pre-server location <checkout> <folder>
```

`<id>` is a worktree's ID, the start of one, or the ID of a run that worked in it. A copy is in use until its shell, and everything started from it, exits. `open` holds the copy until you `release` it. `location` puts a project's new copies in another folder (`default` puts them back beside the checkout).

Edits you make there stay on the host. Pre never copies them into your files by itself. A copy that ran something, has changes, or is kept or in use is never cleaned up automatically. Deleting the host checkout or its `.pre` folder doesn't delete any copies.

## Suggest a checkout in Clone Repository

Run `python3 /path/to/pre/scripts/register-host-project.py` on the host from the checkout root. You can copy the script there on its own. It records the absolute path and Git directory identity in `~/.pre/workspaces.json` for this account (checkouts Pre makes are listed there too). Custom locations work across restarts.

Registration only supplies a suggestion. Pre checks ownership, access and identity again before cloning. If you replace a checkout, register the new one before using that path again.
