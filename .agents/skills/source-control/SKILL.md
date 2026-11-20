---
name: source-control
description: Use when implementing Git status, diffs, staging, commits, branches and remotes, or optional GitHub pull-request features through the gh CLI.
---

Resolve the repository root for the selected workspace. Parse machine-readable output: `git status --porcelain=v2 -z --branch` for status and NUL-delimited paths elsewhere. Track index and worktree changes separately, including when a file appears in both. Stage hunks by building a patch and applying it with `git apply --cached`. Pass `--` before paths. Test partial staging, renames, untracked files, a conflict, detached HEAD and paths beginning with a dash.

Run every Git command with `GIT_TERMINAL_PROMPT=0` and no stdin so a credential prompt fails fast instead of hanging, and show Git's message. Background refreshes also set `GIT_OPTIONAL_LOCKS=0` so they never fight a user's command for the index lock. Refresh on command completion, disk changes and window activation, coalescing bursts.

Keep GitHub state specific to the selected remote and host. Probe gh presence and `gh auth status --hostname <host>` separately. Use `--json` output for PR data, surface actionable command failures, and preserve the typed title and body if submission fails. Without gh, or when signed out, local Git must work unchanged. Exercise remote writes with a local bare Git remote or a fixture gh.
