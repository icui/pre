# Git contract

One contract governs Git in Pre, whichever backend runs it: host Git on Mac (and on Pre Server), and embedded Git (libgit2, `Sources/PreGit`) for local iPad repositories. Plan step 26 defined it. Steps 7, 12, 13 and 31 implement against it and extend the cases as operations land.

## Run it

- `scripts/git-fixtures.sh <dest> [scenario …]` builds disposable repositories. Identity, dates and configuration are fixed (`GIT_CONFIG_GLOBAL=/dev/null`, `GIT_CONFIG_NOSYSTEM=1`, one minute per commit from 2026-01-01Z), so commit IDs come out the same on every run. It replaces only directories it made itself (marked by `pre-fixture` in their Git directory) and stops if anything else is at a scenario's path. Open one in Pre Dev to try the Git UI by hand.
- `scripts/git-contract.sh [--filter <text>] [--keep] [--record]` builds libgit2 if needed, builds `pre-git-contract` with `PRE_EMBEDDED_GIT=1` in `.build/embedded-git`, and runs every case against both backends. It takes about 45 s. Each backend gets a fresh fixture at the same path, because remote URLs and `.gitmodules` record absolute paths. It prints one row per case, then for each backend: missing required, unsupported optional, failures, deferred. Full output goes to `build/git-contract/results.json`. Exit status 1 means a fail or differs.
- `--record` stores host results in `Tests/GitContract/host-reference.json`, with fixture paths written as `<work>`. Without it, the run reports whether host Git still matches the reference, which catches fixture nondeterminism and Git version drift. A plain `swift build` also builds a host-only `pre-git-contract`.
- Cases live in `Sources/PreGitContract/Contract.swift` and the observer in `Observer.swift`. `Backends.swift` runs every case through the same `GitService` adapters the apps use (`HostGitService` in EditorCore, `EmbeddedGitService` in PreGit); only snapshots still go around the service. To add a case, add a scenario function to the fixture script if needed and a `ContractCase` line, then rerun with `--record`.

## How a case is judged

Host Git reads the result of both backends (`Observer.state`, read-only with `GIT_OPTIONAL_LOCKS=0`):

- HEAD (symbolic target or detached ID)
- every ref with its object, including `refs/pre/*`
- index entries (`ls-files --stage`: mode, object, stage, path)
- worktree files with kind (file, exec or link) and content digest
- the operation in progress (merge, rebase, cherry-pick, revert)
- lock files in the Git directory
- `branch.*` and `remote.*` configuration
- `fsck --full --strict`

Lines compare byte for byte, so NFC and NFD spellings differ. Operations run with one fixed author and committer date, so equal commit IDs mean equal trees, parents, messages and signatures.

Per backend, a case is:

- **pass**: it met the expectation (`succeeds`, or `fails` leaving every observed line unchanged). fsck stayed clean, no new lock file appeared, and for snapshots the index entries, HEAD and the index file's bytes are unchanged.
- **differs**: both passed, but the value or the resulting state isn't host Git's.
- **missing**: the backend doesn't implement the operation yet. This counts against required cases only.
- **unsupported**: an optional-feature case where the backend reported the limitation before writing and the repository is unchanged. This is the correct outcome for a feature a backend lacks.
- **fail**: anything else, including writing despite a limitation, or a failed write that changed state.
- **deferred**: exercised by a later step.

## Required behavior

Both backends must do all of this on supported repositories:

- **Status**: branch, or detached, or unborn with its branch name. HEAD ID, upstream with ahead/behind, operation in progress. Per path, index and worktree letters as in porcelain v2: `.` unchanged, `?` untracked, `R` with its source path for staged renames. Conflicts are `UU`/`AA`/`UD`/`DU`/`AU`/`UA`/`DD` from which stages exist. Untracked directories are listed file by file (`-uall`). Paths are literal and byte-exact: a leading dash, tab, newline, quotes, backslash, glob characters, non-Latin names, symlinks and binary files all work. On macOS `core.precomposeUnicode` makes decomposed names appear precomposed.
- **History**: commits from HEAD with parents, subject, author and author date, newest first, and empty on an unborn branch. Pages skip a number of commits; a path (file or directory) keeps only commits whose entry there differs from every parent's.
- **Display patches**: what diff and commit panes show, as `git diff -M` and `git show --pretty=medium` print them, for staged and unstaged files (with a rename's source), untracked files, everything since HEAD, and a commit. Byte-exact except the rename similarity percentage, which libgit2 scores differently; the harness masks it. A merge commit shows its header and message only on embedded Git, while host Git adds its combined diff (no fixture has a merge commit yet).
- **Diffs**: staged (HEAD or the empty tree to the index) and unstaged (index to worktree). Hunks are `-a,b +c,d` with context 3 and lines with their origin. Binary files are flagged without hunks, and mode-only changes have no hunks.
- **Staging**: whole files, including deletions, untracked files, and conflicted files (staging resolves them). Unstaging restores the HEAD entry, or removes the entry before the first commit. Unstaging a rename restores both paths. Hunks stage and unstage by applying a one-file patch to the index only (`git apply --cached [-R]`), and the worktree bytes never change.
- **Commits**: the index on HEAD, including the first commit and a commit on detached HEAD. The message gets `--cleanup=whitespace` (`#` lines kept). During a merge the merged commits become further parents and the merge state ends. A commit with unresolved conflicts is refused. Amend keeps the author, date and parents and refuses during a merge. Sign-off goes after the body or joins its trailers, above trailing `#` lines (Git takes them for comments), and isn't repeated when it's already last. Embedded Git differs on purpose for a message that is only `#` lines: Git would make the sign-off its subject, embedded signs at the end.
- **Discard**: tracked files go back to their index content, and staged work survives. Untracked files go to the Trash, which Pre does itself, not Git.
- **Ignored files**: which given paths are untracked because of `.gitignore` or `.git/info/exclude`; tracked and missing files aren't.
- **Branch Changes**: local and remote-tracking refs as full refnames without `<remote>/HEAD`, and what `<remote>/HEAD` points to. Against a base ref: files and line counts from the merge base to HEAD with renames (`base...HEAD`), the commits in `base..HEAD`, the base's commit, and one file's patch as `git diff -M base...HEAD` prints it (`branch-diff` fixture: a rename, deletion, addition and edit after the base moved on).
- **Returned commits** (`return.*`, step 61): import a thin bundle on top of known history to a private ref, then move a local branch only by fast-forward from where Pre left it. A truncated bundle, local commits, rewritten history, a checked-out branch (here or in a linked worktree), a deleted branch and a taken name leave the branch as it was. Before a merge (step 62): whether a commit is contained in another and merges cleanly in memory, then replacing or deleting a local branch only from the exact expected commit and never while it's checked out. `branch-diff.compare-other` compares a branch that isn't checked out.
- **Taken commits** (`take.*`, steps 67 and 68): import a host's branch to its tracking ref, how both tips stand, which local branches have a commit, the subjects only one side has, which files would conflict, then a fast-forward or the files in its way. Merging a commit by ID (`mergeCommit`) labels the conflict with the full ID, as Git does.
- **Branches**: list local branches with upstream and current. Create at HEAD and switch, keeping local changes. Switch refuses when local changes would be overwritten and leaves everything as it was. A branch name wins over a same-named tag. Create at a commit and switch, which refuses and creates nothing when local changes would be overwritten. Creating and switching refuse during a merge, rebase or cherry-pick, even a resolved one at the same tip (`*.branch-refused`).
- **Merge and cherry-pick**: fast-forward, up to date, or a merge commit titled `Merge branch 'x' into y` (no `into` on `main` and `master`). Unrelated unstaged edits stay. Conflicts leave the operation in progress, to conclude with Commit, Continue or Abort. Embedded Git cleans up after a cherry-pick that changes nothing, where host Git leaves it in progress. Continuing a cherry-pick on embedded Git drops only the conflict list from `MERGE_MSG` and keeps the message's own `#` lines; host Git strips them all, and refuses when nothing is left. `rebase-conflict.cherry-pick-continue-hash` compares them with another `core.commentChar`.
- **Revert to a commit**: index and tracked files as in that commit; HEAD and untracked files stay.
- **Conflicts**: list unmerged paths with stage mode and object per side. Resolve by writing and staging, then commit the merge. Abort a merge or rebase. Continue a rebase.
- **Snapshots** (steps 31 and 37): build the tracked worktree tree and the staged tree without writing the live index. Keep the worktree tree as a commit on HEAD, or as a root commit on an unborn branch, under `refs/pre/snapshots/<commit>`. HEAD, branches and remotes stay unchanged.
- **Locks**: a foreign `index.lock` or ref lock makes a write fail at once without waiting, and the lock is left alone.
- **Remotes**: `fetch --all --prune` (including a pruned branch), pull that fast-forwards, merges (Git's `Merge branch 'main' of <url>` message, URL without `.git`), stops on a conflict with Git's marker labels and merge message, or refuses over local edits it would overwrite; push to the upstream, publishing a new branch with its upstream, a non-fast-forward rejection, and `--force-with-lease` that succeeds or refuses a stale lease. Cases run against the bare `<scenario>-origin.git` beside the `remote` and `remote-dirty` fixtures; the harness acts as another collaborator (`originCommit`, `originGit`) and reports the origin's refs (`originRefs`). Authentication, server identity, offline pushes and lost replies need a network server, so `scripts/verify-ipad-git-remotes.sh` checks them in the iPad simulator.

## Optional features

Host Git keeps every extra it has. A backend that lacks a feature must detect it and say so before a write. Reads may continue.

| Feature | Host Git | Embedded Git | Embedded policy |
|---|---|---|---|
| Hooks | runs them | never runs them | refuse commit, merge and cherry-pick (`GitLimitation.hooks`), except a Skip Hooks commit when the only hooks are ones `--no-verify` skips |
| Clean/smudge filters (LFS) | only with the filter program installed | not supported | refuse every write when any attribute names a filter, configured or not (`filters`) |
| Submodules | yes | not supported | refuse every write (`submodules`) |
| Reftable, SHA-256, unknown extensions | yes | refused at open | everything reports `unsupportedRepository` |
| Linked worktrees, signing, gc, gh | yes | not yet | outside the contract cases for now |

Embedded Git goes by the attribute alone because a clone of an LFS repository on iPad has `filter=lfs` but no filter configuration (`git lfs install` writes it globally). Committing there would store raw binaries where collaborators expect pointers (`lfs-clone` fixture). Host Git without LFS configuration does the same and commits the raw bytes.

Host Git also lacks a feature when the filter program is missing. With `filter.lfs.required` and no `git-lfs`, even `git status` fails (`git-lfs filter-process: command not found`). `HostGitService` reports this as a limitation and refuses every write before running Git, as embedded does; Pre on Mac shows the message in Changes.

## Results (2026-12-26)

Step 61 added nine `return.*` cases and `branch-diff.compare-other` afterwards. They pass on both backends; the full contract hasn't been rerun, so the counts below don't include them.

Git 2.54.0 (Apple Git-157), libgit2 1.9.8 macOS slice, 137 cases, run through the `GitService` adapters (step 13 replaced the three deferred transport cases with eleven remote cases; step 7 added `partial.commit-tracked`, `renames.commit-all`, `partial.discard-hunk`, `merge-conflict.take-sides`, two merge-message reads, three line-count reads, three history pages, six display-patch reads, four branch comparisons and five change-set summaries).

| | pass | missing required | unsupported optional | deferred | fail or differs |
|---|---|---|---|---|---|
| Host | 135 | 0 | 2 | 0 | 0 |
| Embedded | 129 | 0 | 8 | 0 | 0 |

- **Host, unsupported optional:** `lfs.status` and `lfs.stage-commit`, because git-lfs isn't installed here.
- **Embedded, missing required:** none (step 12 completed `merge-conflict.abort`, `rebase-conflict.continue`, `rebase-conflict.abort`, and `merge-conflict.take-sides`, including host Git's `rebase-merge` state with `interactive` marker).
- **Embedded, unsupported optional:** hooks commit, LFS commit (configured and clone-style), submodule commit, and reftable and SHA-256 status and commit, all reported before writing.
- **Embedded matches host byte for byte** on these: every status (including all unusual paths and conflict kinds), history, diff, change-set summary (including `--unified=1` hunk-header context), branch and conflict read, all staging and hunk cases, commits (equal commit IDs, so message cleanup and merge parents agree), discard, branch create and switch, the refused switch, the locked index, merge resolution, and the snapshot commit IDs and staged trees. Embedded also passes `unborn.snapshot`.
- Embedded reads status in the LFS fixture without the filter. That fixture holds pointer files, so it's correct there. With smudged content, embedded status would show modified files, so the UI must show the filters limitation in Changes too.

Findings while building it, now handled in PreGit:

- libgit2 reads the user's `~/.gitconfig` and system config unless the search paths are changed (`GitRepository.ignoreUserConfiguration`). The harness does this, as host Git does with `GIT_CONFIG_GLOBAL=/dev/null`.
- `git_apply` has no reverse option. `applyToIndex(reverse:)` reverses the patch text: it swaps hunk ranges, `+`/`-` lines and file modes, and swaps the `---`/`+++` names while keeping the `a/` and `b/` sides, inside the quotes of C-quoted names (`"a/tab\there.txt"`). Swapping whole lines, or dropping two bytes from a quoted name, fails with "mismatched old path names" (`paths.unstage-hunk-quoted`).
- Paths passed to libgit2's reset and checkout are pathspecs (globs). `unstage` writes exact HEAD entries and `discard`/`patchText` set `GIT_DIFF_DISABLE_PATHSPEC_MATCH`/`GIT_CHECKOUT_DISABLE_PATHSPEC_MATCH`, so `glob*[x]?.txt` means only itself.
- Git ends a `---`/`+++` name that contains a space with a tab; libgit2 doesn't, so `displayPatch` adds it (`tabAfterSpacedNames`).
- `snapshot` builds both trees in the repository's in-memory index (`git_index_update_all`, `git_index_write_tree`), then rereads it from disk. The index file's bytes stay identical, which the harness checks.
