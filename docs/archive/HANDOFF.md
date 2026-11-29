

## Model picker scroll edges · 2026-11-26

- **Request** — Address the cutoff at both ends of the picker and check the system app convention.
- **Changes** — In ChatsUI.swift the list runs between native safe-area bars with scroll-content margins. Added usage to the chats help topic and the layout pattern to the native-editor skill.
- **Verified** — Compared the toolbar and scroll area in System Settings and checked Apple's scroll view guidance. Ran `scripts/build-app.sh`, opened File → New Chat → model picker → Configure Models, inspected the top, scrolled partway and captured the native blur at both bars. Scrolled to the end in both modes. The final switch and Fixture row ended at y=810, above the fixed action at y=833. Quit Pre and verified exit.
- **Next** — Resume step 19b from Current state.

## Increase model picker button clearance · 2026-11-26

- **Request and change** — Give Configure Models more breathing room and balance its margins. Increased the shared vertical inset in ChatsUI.swift from six to nine points.
- **Verified** — Ran `scripts/build-app.sh`, opened File → New Chat → model picker, and checked the footer crop. The scroll frame ended at y=825 and the button began at y=834. The visible gaps at the divider and lower rim were about nine points each.
- **Needs human check** — Confirm the revised spacing looks balanced at your display scale.
- **Next** — Resume step 19b from Current state.

## Center the model picker footer button · 2026-11-26

- **Request** — Correct the low button position in the compact footer.
- **Changes** — In ChatsUI.swift, moved the bottom scroll margin into the list contents and gave the footer six points of padding on each vertical edge.
- **Verified** — Built with `scripts/build-app.sh`. In New Chat → model picker, checked a cropped screenshot and the accessibility frames. The list ended at y=831 and Configure Models began at y=837. The 24-point button had six points of visible clearance above and below. Opened Configure Models and pressed Done. Quit Pre and verified exit.
- **Next** — Resume step 19b from Current state.

## Compact model picker footer · 2026-11-26

- **Request** — Reduce the height of the background around Configure Models.
- **Changes** — Reduced vertical padding on the bottom safe-area bar in ChatsUI.swift from 10 to 3 points.
- **Verified** — Ran `scripts/build-app.sh`, then opened New Chat → model picker → Configure Models → Done. Accessibility frames in both modes showed a 368-point popover, down from 382, with a 260-point scroll area and a 24-point action button. Quit Pre and verified exit.
- **Next** — Resume step 19b from Current state.

## Follow-up review of pre-19c fixes · 2026-11-28

- Checked the updated implementation. Remaining issues: ACP proceeds if plan mode is refused and offers Allow for unknown permission kinds; queue/retry resolves the current profile at dispatch; after the cancel grace period ACP can route late updates to the next turn; Claude session grants forward every suggested permission update without checking its destination.
- Verified: `timeout 120 scripts/test.sh --filter 'AgentConnectionTests|AntigravityChatAdapterTests|CodexChatAdapterTests|ClaudeChatAdapterTests|ChatSessionsTests'` passed 67 tests. Offline `codex app-server generate-json-schema --out <temporary directory>` confirmed the per-turn sandbox policy shapes. No live provider or UI exercise. Pre was closed.
- Next: Exercise a refused Antigravity Plan setter and ensure the prompt is withheld, then cover mode capture at Send, late ACP events after timeout and scoped Claude grants before 19c.
