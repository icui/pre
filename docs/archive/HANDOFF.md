

## Model picker scroll edges · 2026-11-26

- **Request** — Address the cutoff at both ends of the picker and check the system app convention.
- **Changes** — In ChatsUI.swift the list runs between native safe-area bars with scroll-content margins. Added usage to the chats help topic and the layout pattern to the native-editor skill.
- **Verified** — Compared the toolbar and scroll area in System Settings and checked Apple's scroll view guidance. Ran `scripts/build-app.sh`, opened File → New Chat → model picker → Configure Models, inspected the top, scrolled partway and captured the native blur at both bars. Scrolled to the end in both modes. The final switch and Fixture row ended at y=810, above the fixed action at y=833. Quit Pre and verified exit.
- **Next** — Resume step 19b from Current state.
