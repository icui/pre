

## Model picker visibility · 2026-11-26

- **Request** — Remove the picker footer help and configure which vendor models appear as catalogs change.
- **Changes** — ChatsUI.swift adds Configure Models for Claude and Codex. Save hidden IDs per provider, show additions automatically and prune retired IDs on catalog refresh. AgentModels.swift distinguishes an unreadable Codex cache from a valid empty catalog. Updated docs/help/08-chats.md.
- **Verified** — `timeout 120 scripts/test.sh --filter catalogChoicesUseCodexModelAndEffortOnStartAndResume` passed. `scripts/build-app.sh` signed the bundle. In File → New Chat, opened Configure Models, unchecked Opus 5.5 and chose Done. Its row disappeared, then returned after rechecking it. Quit Pre and verified exit. Vendor catalog turnover was not exercised live.
- **Note** — Hiding the model a chat uses leaves its selection and effort intact.
- **Next** — Resume step 19b from Current state.
