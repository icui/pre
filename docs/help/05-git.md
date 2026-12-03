# Git and worktrees

Open **Changes** in a Git workspace. Each changed file shows its added and removed line counts; select a file to inspect its diff, with old and new line numbers shown beside each hunk line. Stage the file or individual hunks, review the staged changes, then enter a message in the commit box below the branch controls and commit. Use Unstage to move a staged change back to the working tree.

The menu beside the commit message chooses what a commit includes: Automatic (staged changes if there are any, otherwise every tracked change), Staged Only, All Tracked Changes, or All Including New Files. Pre remembers your choice for every window and the next launch.

When On-Device Intelligence is available and **Auto-Generate Commit Message** is enabled in Settings, Pre drafts a commit message from the included changes and displays it as gray placeholder text in the commit box. Clicking **Commit** without entering text uses that suggested message. Click the sparkle button beside the commit options menu to insert the generated message as editable text (or draft one on demand when auto-generation is off). Pre never commits automatically.

Use the branch controls in Changes to create or switch branches. Fetch to update remote information, pull to integrate incoming commits, and push to publish local commits.

## Work on a separate checkout

Open **Worktrees** and choose **New Worktree**. Pick a new or existing branch and a destination. Open the linked checkout in its own window to edit and run tasks there. Choose **Open Main Checkout** to return.

To bring work across branches, use Merge for a branch or Cherry-Pick for an individual commit in Changes.
