---
name: interface-intelligence
description: Use when implementing the curated sidebar ranking, the unified input box's deterministic matches and intent preview, or anything that calls Apple's on-device Foundation Model (AFM3) through the FoundationModels framework.
---

Put every decision behind the interface-intelligence protocol in `EditorCore`, with three implementations: the deterministic curated algorithm, the Foundation Models one, and a fixture model that replays recorded outputs for `scripts/test.sh`. Build and test each surface with the model off first; the model only reorders curated candidates and explains them, and never invents an entry.

- **Never wait for the model.** Clicks, drags, swipes, opening and the input box's deterministic matches never involve it. Run inference off the main actor, and drop a late result if the user has already acted or the input changed.
- **Same action, same result.** Use greedy decoding and cache decisions per input, so ranking changes only with new context.
- **Confirm before acting.** The intent preview shows its interpretation and target ("Run in terminal", "Send to Fix parser") in the popover sheet and does nothing until the user confirms. A `$` or `/` prefix forces the intent without the model. The model never edits files, runs commands or answers approvals.
- **Bounded context.** Give the model a compact structured summary of workspace state (entry kinds, titles, states, recent signals), never whole files.
- **Not Just type.** Just type (typing with no text input focused moves focus to the box) uses no model and belongs to the native-editor skill; this skill covers what the box does with the text.
- **Unavailable is normal.** Apple Intelligence may be off, unsupported, downloading or in low power. Then ranking uses the curated algorithm alone and the intent preview section is omitted, with a short note only when no deterministic result matches. Re-check availability when it changes; don't cache "unavailable" for the session.
- **Rows don't move under the user.** Defer reordering while the pointer or keyboard focus is in the sidebar.

## Framework findings (macOS 27.2 SDK, this Mac, 2026-11-21)

- `SystemLanguageModel.default` (macOS 26+) is the only on-device entry point. The app can't choose the size: `variant` (macOS 27+, read-only) reports `.core3` ("AFM 3 Core") or `.coreAdvanced3` ("AFM 3 Core Advanced"). This Mac reports Core Advanced, available, with an 8192-token `contextSize`, tool calling and guided generation, but not `reasoning`. On macOS 26, `contextSize` is 4096.
- The deployment target stays macOS 26; gate variant-dependent behavior with `#available(macOS 27, *)` and size prompts for the smaller context.
- `PrivateCloudComputeLanguageModel` (macOS 27+) is off-device and out of scope: no workspace content leaves the Mac for interface decisions.
- Proposed, not yet tried: guided generation into a small `Generable` type (intent kind, target entry ID, one-line reason) instead of parsing free text, validating the target ID against the current entries before showing it.
- Record latency per variant and the intent preview scenario list results here when step 17 measures them.
