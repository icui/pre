

## Model visibility switches · 2026-11-26

- **Request** — Modernize the checklist, correct its scrollbar position and record the control preference.
- **Changes** — ChatsUI.swift uses labeled native switches and insets row contents inside a full-width scrolling region. Updated AGENTS.md with control and scrollbar guidance and docs/help/08-chats.md with switch usage.
- **Verified** — `scripts/build-app.sh` signed the bundle. Opened New Chat → model picker → Configure Models. Accessibility frames showed a 300-point scroll area ending at x=1427 and a scrollbar ending at x=1428. Switched Opus 5.5 off and on, confirmed its picker row disappeared and returned, then quit Pre and verified exit.
- **Next** — Resume step 19b from Current state.
