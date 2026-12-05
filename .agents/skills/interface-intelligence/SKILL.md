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
- **Don't cancel model work from a view's `onDisappear`.** SwiftUI `List` rows (the Changes commit box) disappear when scrolled out of view or recycled, which silently dropped auto-generated commit messages. Keep the task on the model and guard its result with a context key instead.

## Framework findings (macOS 27.2 SDK, this Mac, 2026-11-21 / Step 16 verified 2026-11-25)

- `SystemLanguageModel.default` (macOS 26+) is the only on-device entry point. The app can't choose the size: `variant` (macOS 27+, read-only) reports `.core3` ("AFM 3 Core") or `.coreAdvanced3` ("AFM 3 Core Advanced"). This Mac reports **AFM 3 Core Advanced**, available, with an **8192-token** `contextSize`, tool calling and guided generation, but not `reasoning`. On macOS 26, `contextSize` is 4096.
- The deployment target stays macOS 26; gate variant-dependent behavior with `#available(macOS 27, *)` and size prompts for the smaller context.
- `PrivateCloudComputeLanguageModel` (macOS 27+) is off-device and out of scope: no workspace content leaves the Mac for interface decisions.
- **Guided generation without Swift macros**: use `DynamicGenerationSchema` + `GenerationSchema(root:dependencies:)` + `GeneratedContent` (macOS 26.0+, zero compiler macros, avoids CLT SwiftPM macro plugin issues) with `GenerationOptions(samplingMode: .greedy, maximumResponseTokens: ...)`.
- **`GenerationSchema` dependency gotcha**: never pass inline nested `DynamicGenerationSchema` objects in `dependencies:`; `GenerationSchema` throws `"<Root> contains two or more types named <Nested>"`. Pass `dependencies: []` when child schemas are embedded inline, and only pass schemas in `dependencies:` when referenced via `DynamicGenerationSchema(referenceTo:)`.
- **Prompt layout for 3B models**: place `User input: "..."` at the **end** of the prompt (after compact tasks/commands/settings lists capped to ≤10 tasks, ≤16 commands, ≤12 settings on 8192 tokens; tighter on 4096). Validate all target IDs, task labels, and `SettingsRegistry` keys (`agentPolicy == .proposeChange` only) strictly before showing any preview.
- **Slot-number enums for reordering**: map sidebar candidate IDs and search result file keys to compact `"1"..."N"` strings in `DynamicGenerationSchema(anyOf: slots)` so guided decoding stays fast and immune to long paths or special characters.

## Live benchmark results (`PRE_LIVE_AFM3=1 scripts/test.sh --no-parallel --filter liveAFM3ScenarioBenchmark`)

Measured on **AFM 3 Core Advanced (8192 tokens)** with `samplingMode: .greedy`:

- **Sidebar smart boost** (`5` candidates): `1314 ms` cold, `18 ms` cached; preserved unsaved + build-error priority (`Tasks.swift`, `TasksTests.swift`, `PaneSurfaces.swift`, `SettingsView.swift`, `README.md`) with grounded reasons (`unsaved edits`, `build errors`, `Modified in Git`, `Closed just now`, `Recently used`).
- **Prewarming + compact schema**: prewarm single-shot `LanguageModelSession` pools (`prewarm(promptPrefix:)` with static instructions + workspace prefix, consumed once per call so `transcript` stays single-turn) when the unified input box opens (`prewarmIntentClassifier`) and when Find in Files opens/focuses (`prewarmSearchProposal`, placing `Question:` after the stable workspace prefix). Compacting `classifyIntent` to 5 fields (`kind`, `targetID`, `payload`, `includeGlob`, `settingScope`) while letting `IntentPreviewValidator` synthesize crisp deterministic reasons cuts intent latency from `1640–2007 ms` down to **`1225–1505 ms`** (`10/10` accurate).
- **Unified input Intent Preview** (`10/10` scenarios accurate, **`1225–1505 ms`** prewarmed + compact schema; previously `1640–2007 ms` cold):
  - `"build the app"` → `task("Build Pre")` (`1985 ms`)
  - `"run the test suite"` → `task("Run Tests")` (`1917 ms`)
  - `"make font size 15"` → `settingChange("editor.fontSize", 15, workspace)` (`1874 ms`)
  - `"turn on word wrap"` → `settingChange("editor.wordWrap", true, workspace)` (`1858 ms`)
  - `"commit fix sidebar ranking"` → `commitMessage("fix sidebar ranking")` (`1918 ms`)
  - `"where do we parse tasks.json"` → `findInFiles("tasks.json")` (`2007 ms`)
  - `"list files in terminal"` → `terminalCommand("ls -la")` (`1817 ms`)
  - `"open settings"` → `command("settings", "Settings…")` (`1685 ms`)
  - `"set claude cli path to /usr/local/bin/claude"` → `nil` (`readOnly` setting blocked, `1640 ms`)
  - `"hello there"` → `nil` (ambiguous rejected, `1673 ms`)
- **Chat message target (Step 17)**: rule 7 `chatMessage` (questions or requests for explanation no other rule performs), `targetID` = exact title from a `Chats:` list of up to 6 active chats (in the per-call prompt, not the warm prefix), else new chat. The validator always sends the typed text (the model once shortened "what does ChatPromptBuilder reserve for history" to "ChatPromptBuilder") and an unknown title falls back to a new chat. Live on this repo all 10 scenarios above kept their kinds; "explain how chat profiles are stored" → new chat, "in the explain how chat profiles are stored chat, ask which scope wins" → that chat. "run the test suite" picks "Build Pre" when the test task is named "Test EditorCore" (pre-existing). `PreIntelligenceDebug` NSLog lines didn't show in `log show` this time; read the suggestion row through the AX tree instead (row value starts with "Suggested action:").
- **Find in Files multi-filter search plan (Step 25)**:
  - Prewarmed single-shot guided generation (`SearchPlanProposal`, `maximumResponseTokens: 220`) selecting 1–4 clauses from `symbol`, `path`, `coOccurring`, `text`, `regex` plus `contentScope` (`all`/`code`/`tests`/`docs`) and `gitScope` (`all`/`modified`/`recent`), executed in parallel locally and merged/deduplicated by `WorkspaceSearchEngine.searchPlan`.
  - `"where do we parse tasks.json"` → `[symbol: parseTasks|TasksFile | path: Tasks.json]`, `scope=code` (`2351 ms` warm)
  - `"find sidebar swipe close handling"` → `[all: sidebar swipe close | symbol: SidebarHandler]`, `scope=code` (`2791 ms` warm); `coOccurring` (`all:`) catches real files even when the guessed symbol name doesn't exist verbatim.
  - **Generic-folder `path` guard**: AFM3 occasionally puts a bare top-level folder like `Sources/` into a `path` clause; `SearchProposalValidator.validatePlan` converts bare top-level directory names (`sources`, `src`, `tests`, `docs`, etc.) into `includeGlobs` (`Sources/**`) instead of letting them match every file as a path hit.
  - **Refinement (`refineSearch`)**: bounded single-shot fallback (40 paths on 8192 tokens, 22 on 4096) offered via **Dig Deeper** only when an active plan returns ≤1 file. It gets paths ranked for the question (`WorkspaceNameIndex.rankedFiles`), not the first files in listing order. Measured weak (2026-12-04: right file in top 5 for 1/8 and 0/2 misses, with either path list; the model mostly repeats its earlier clauses), so it is not run automatically.
  - **Grounding in real names (`WorkspaceNameIndex`, `SearchGrounding.swift`)**: before `proposeSearch`, rank workspace files by question words found in path words, file names and declared names (camelCase split, crude stemming, stop words), and send the top 8 paths and 12 declared names as per-call prompt lines after the warm prefix. Live on this repo, 18 questions with known answer files (`PRE_LIVE_AFM3=1 scripts/test.sh --filter groundedSearchBenchmark`): right file top 1 in 12/18 (3/18 ungrounded), top 5 in 16/18 (6/18); +~160 ms local lookup, +~300 ms model time; index build ~1.2 s, done when Find opens. Single lowercase words and test names longer than 6 words are dropped from the names list; only code and text files are listed.
  - **Embeddings don't help here**: `NLEmbedding.wordEmbedding` neighbors are general English ("hunk" → "gristle"); semantic synonyms ("kill"/"stop") score as unrelated (distance 2.0). `NLEmbedding.sentenceEmbedding` over file names fused with the word ranking didn't change outcomes (16/18 either way) and lowered the vocabulary's MRR (0.90 → 0.76); for command preselection it moved one of 20 paraphrases into the top 16 (13 → 14). ~1.5 ms per vector. Not used.
  - **Git scope guard**: the model reads "files changed on disk" as `gitScope: modified` and finds nothing; `validatePlan` keeps a Git scope only when the question has a Git cue (`asksAboutGitChanges`).
- **Find in Files result-file reordering** (`3` matched files): `1628–1754 ms`; promoted implementation `Sources/EditorCore/Tasks.swift` above `README.md` and `Tests/EditorCoreTests/TasksTests.swift` with one-line reasons grounded strictly in matched lines.
- **Chat Context Picker suggestions (Step 25)**: `suggestChatContext` uses slot-number enums (`"1"..."N"`, bounded to 18 candidates on 8192 tokens / 10 on 4096, `maximumResponseTokens: 180`), validated by `ChatContextSuggestionValidator` (up to 3 real candidates, never invents files, attaches only on click). File candidates are the focused editor file plus `WorkspaceNameIndex.rankedFiles(for: draft)`, listed before outputs and skills so the 18-candidate cut doesn't drop them; build candidates say whether the run failed. Live (`--filter groundedChatContextBenchmark`, the 18 questions as drafts): right file among 10 candidates 18/18 (14/18 with the old path-word ranking), suggested by the model 17/18 (13/18).

## Sidebar row limits and extra entries

`DynamicSidebarOrder.sorted` takes `unlimitedIDs` (unsaved files plus `suggestedExtras`), which are kept like open entries without counting toward `limits`, and `priorityIDs` (build errors or unreviewed agent changes, from `curatedRanking`), which fill limited rows first but still count. `suggestSidebarExtras` runs after the boost in the same background task. It gets up to `SidebarExtrasRequest.perGroup` most recent hidden entries per limited group (computed with `sidebarList(includeSuggestions: false)` so current suggestions don't change the hidden set) plus current-work lines. `SidebarExtrasValidator` keeps at most one listed entry per group with a non-empty reason. Extras are held with the boost while the sidebar is frozen. The switch is `sidebar.suggestExtraEntries`. The `-PreIntelligenceFixture` provider suggests the first hidden entry with the reason "Fixture suggestion".

## Not a chat provider (step 31)

AFM3 is used only for the intent preview, Find in Files proposals, the sidebar boost, commit messages and chat titles; chats go to the CLI agents (decision `afm3-interface-only`). The on-device chat adapter and its prompt budgeting were removed.

## Chat titles

`generateChatTitle` runs once per chat, after `finishRun` for its first turn (ended, failed or stopped), from `ChatSession.titleRequest`: the first message, the start of the reply, and the edited files. It is skipped for plan-step chats, and the result is dropped unless the title is still the first-line title (`hasFirstLineTitle`). It is applied after the sidebar hold ends. It is uncached because each chat asks once.

## Ask about Pre (⌘L answer)

A question in the input box that `HelpContextSelector.passage(for:minimumDistinctWords: 1)` maps to one Guide section gets `answerHelpQuestion` (single-shot, no history) instead of `classifyIntent`; a nil answer falls back to the intent preview. The popover shows **Answer from the User Guide**, the answer, and an "Open “Topic”" row; the deterministic **Ask in New Chat** row covers follow-ups. Live findings (2026-12-03): put `answer` **before** `answered` in the schema. With `answered` first, the model declined questions the section covered (worktrees, tasks); answer-first answers them in about 1.1–1.6 s and still declines unrelated ones ("rebase onto main", "deploy to AWS") with `answered: false`. Section ranking counts a heading word again when the body uses it, or a topic's introduction ties with the section that explains it. Eligibility is by distinct question words (chats need 2), never by that score, so one repeated word can't attach a passage to a chat.

FoundationModels notes from that adapter, for any future streaming use: `LanguageModelSession.streamResponse(to:options:)` snapshots carry the cumulative `String` so far, so emit the suffix as a delta while it extends the previous snapshot and replace the text otherwise. Cancelling the consuming task ends the stream; map `CancellationError` to cancellation and `GenerationError.exceededContextWindowSize` / `.guardrailViolation` to plain-language failures. About 3 bytes per token is a safe estimate for code and English.
