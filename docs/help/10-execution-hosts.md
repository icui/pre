# Execution hosts

An execution host is a Mac or Linux computer you reach over SSH where Pre can run work. You edit on this device, and work on the host runs in a [workspace checkout](#workspace-checkouts) there. Outside those worktrees, Pre never edits or browses the host's files; it only reads [a file you open](05-git.md#files-on-a-host) from a link. **Settings → Hosts** is where you add, connect, disconnect and remove hosts. Each workspace picks where its tasks, terminals and new chats run with the [location button](04-terminal-and-tasks.md#choose-where-work-runs) in its title bar. Hosts belong to this Mac, so they work with no folder open.

## Add a host

- **Add SSH Alias** lists the hosts in `~/.ssh/config` (and the files it includes). Pre uses that configuration: host name, user, port, keys, the SSH agent and jump hosts. Pre doesn't use shared SSH connections (`ControlMaster`), so a host that needs one to get past two-factor sign-in can't be used yet.
- **Add Manually…** asks for a user, host, port and private key. A manual host reads no SSH configuration and uses only that key.

Pre never asks for a password or passphrase. Use a key that's in the SSH agent or has no passphrase.

## Connect to a host

Pre connects when a workspace needs the host. To check a host yourself, click **Connect** in its section. Pre installs the matching Pre Server in `~/.pre/server` on the host the first time, and shows:

- **Reaches**: the user, host name and port the address resolves to, and any jump host.
- **Host key**: the fingerprints Pre checks the host against.
- **Pre Server**: its version, platform, release and what it can run.
- **Tools**: open it to see whether the host has Git, the GitHub CLI and each agent CLI, with their versions and paths. For Git, it shows the one Pre uses for projects: `/usr/bin/git`, or else the one in `/usr/local/bin` or `/opt/homebrew/bin`. It looks for the others where tasks and chats without a host profile look. If something is missing, install it in a [terminal there](04-terminal-and-tasks.md#terminals-on-a-host), then click **Check Now**. You only need the agents you use, but work in a project needs Git.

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

## Workspace checkouts

Each [workspace](05-git.md#workspaces) uses a separate folder on the host. Its tasks, terminals and chats share that checkout. Switching workspaces leaves work running. If you change the branch within a workspace, Pre reuses its host folder when it next prepares work there. Finish running work and commit or discard host edits before changing branches. If its host folder was deleted, or another workspace or device now uses it for a different branch, the next run gets a new one.

Only commits move between this device and the host. Pre sends new commits before each run and never copies files as you save.

- **Uncommitted edits stay where they are**, here and on the host.
- **Commits made on the host** come back to your branch. They aren't signed, even if you sign commits here. See [Changes on a host](05-git.md#changes-on-a-host).
- **Build caches stay** in each worktree, so the first build in a workspace takes longer than later ones.

Work on a host needs a Git repository with at least one commit and a branch checked out.

### The first run on a host

The first time a project uses a host, Pre shows how many commits it will send and the **project folder** for its worktrees there. For a project named `app` that's `~/worktrees/app`, where `~` is your home folder on the host, and the branch `main` goes in `~/worktrees/app/main`. You can enter another folder, but not one inside a Git repository. After that, new commits go to this host without asking.

Each device asks once. If another device already sent a project with the same first commit, Pre suggests its folder, so both devices can use the same host checkout for a branch, even if your local folders have different names. For a fork you want to keep apart, choose **Use a Separate Folder**.

### Where worktrees go

The host keeps these choices, so they apply to all your devices. Changing one affects only new worktrees; existing ones stay where they are and keep working.

- **For new projects**: connect the host in **Settings → Hosts**, then click **Change…** next to **Worktree location**. It starts as `~/worktrees`.
- **For one project**: choose **Manage Host Worktrees…** in the location button's menu, then click **Change…** next to **Project folder**.

Pre sends the branch's whole history, including files deleted later. If an old commit holds a password or key, the host gets it too.

If an outgoing commit contains a `.pre` file, Pre sends nothing and names the file and commit. Submodules and shallow or partial clones can't be sent.

### Choices before a run

Usually a run just starts. Pre asks first when something has to be decided. The buttons say **Run** for a task, **Send** for a chat message and **Open** for a terminal. **Cancel** starts nothing.

| What Pre finds | What you can choose |
| --- | --- |
| Uncommitted edits here | **Move & Run** [moves them to the host](05-git.md#files-on-this-device), where they stay uncommitted. **Run Committed State** leaves them out. When the workspace's own choice under **Run On** is another place, **Commit & Run** commits them here and sends the commit instead. |
| New commits here, and uncommitted edits on the host | **Commit on Host** commits the host's edits first, then Pre combines both sides. **Run There as It Is** goes on without your new commits. |
| New commits here that can't go there for another reason, such as a running task, a merge in progress or ignored files in the way | **Run There as It Is** |
| New commits on both sides | [Combine them](05-git.md#new-commits-on-both-sides) |
| Files a hook added to the host's last commit | **Undo Commit** or **Keep Commit** |

If only the host has new commits, Pre brings them here before the run. If files here are in the way, Pre names them, changes nothing and doesn't start the run.

If the host has uncommitted edits and your commits are already there, the run starts and says that your edits here aren't included.

### Manage host worktrees

Worktrees and their build caches stay on the host until you delete them. To free space, choose **Manage Host Worktrees…** in the location button's menu. It lists this project's worktrees on every host, with their size, how much of that Git ignores, when each was last used, and whether it's in use or has uncommitted edits or commits you don't have.

- **Clean Ignored Files…** in a worktree's **…** menu deletes files Git ignores there, such as build output, dependencies and `.env`. Changes and commits stay. Also use it when a build picks up old files.
- **Delete Worktree…** deletes the worktree and its branch on the host. The branch here stays, and running there again makes a new worktree. If work would be lost, Pre says what and asks again.
- **Clean Inactive Build Caches…** cleans every worktree that isn't in use or checked out here.
- **Delete Clean Unused Worktrees…** deletes worktrees that have no work of their own and whose branch is merged or no longer on this device.

Stop a worktree's tasks and replies and close its terminals before you clean or delete it.

Pre never deletes a worktree by itself, because another of your devices may still use it. When you delete a branch or a [local worktree](05-git.md#work-on-a-separate-checkout) here, Pre asks whether to delete what it has on each host too.

Leave `~/.pre/projects/` on the host alone. It holds the Git data behind the worktrees and each project's folder.

### If a worktree can't be used

Pre says why and leaves the folder as it is.

- **Someone switched its branch in a terminal, or a rebase is unfinished**: switch back or finish the rebase in a terminal there.
- **Pre didn't make the folder that has the branch checked out**: save what you need from it, then move or delete it on the host. The next run makes a new one.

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
