---
name: source-control
description: Implement local Git changes and optional GitHub CLI pull-request workflows.
---

Resolve the repository root for the selected workspace. Parse machine-readable Git output with NUL-delimited paths when available. Track index and worktree changes separately, including when a file appears in both. Test partial staging, renames, untracked files and paths beginning with a dash. Refresh on command completion and window activation.

Keep GitHub state specific to the selected remote and host. Probe gh and authentication separately. Use structured output for PR data, surface actionable command failures, and preserve the typed title and body if submission fails. Exercise remote writes with a fixture or a local bare Git remote as appropriate.
