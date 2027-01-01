---
name: interface-intelligence
description: Use when implementing the curated sidebar ranking, the unified input box's deterministic matches and intent preview, or anything that calls Apple's on-device Foundation Model (AFM3) through the FoundationModels framework.
---

Put every decision behind the interface-intelligence protocol in `EditorCore`, with three implementations: the deterministic curated algorithm, the Foundation Models one, and a fixture model that replays recorded outputs for `scripts/test.sh`. Build and test each surface with the model off first. Sidebar ranking and row limits are always deterministic.

- **Never wait for the model.** Clicks, drags, swipes, opening and the input box's deterministic matches never involve it. Run inference off the main actor, and drop a late result if the user has already acted or the input changed.
- **Same action, same result.** Use greedy decoding and cache decisions per input, so ranking changes only with new context.
- **Confirm before acting.** The intent preview shows its interpretation and target ("Run in terminal", "Send to Fix parser") in the popover sheet and does nothing until the user confirms. A `$` or `/` prefix forces the intent without the model. The model never edits files, runs commands or answers approvals.
- **Bounded context.** Give the model a compact structured summary of workspace state (entry kinds, titles, states, recent signals), never whole files.
- **Not Just type.** Just type (typing with no text input focused moves focus to the box) uses no model and belongs to the native-editor skill; this skill covers what the box does with the text.
- **Unavailable is normal.** Apple Intelligence may be off, unsupported, downloading or in low power. Then the intent preview section is omitted, with a short note only when no deterministic result matches. Re-check availability when it changes; don't cache "unavailable" for the session.
- **Rows don't move under the user.** Defer reordering while the pointer or keyboard focus is in the sidebar.
- **Don't cancel model work from a view's `onDisappear`.** SwiftUI `List` rows (the Changes commit box) disappear when scrolled out of view or recycled, which silently dropped auto-generated commit messages. Keep the task on the model and guard its result with a context key instead.

## Framework findings (macOS 27.2 SDK, this Mac, 2026-11-21 / Step 16 verified 2026-11-25)

- `SystemLanguageModel.default` is the only on-device entry point. The app can't choose the size: `variant` (read-only) reports `.core3` ("AFM 3 Core") or `.coreAdvanced3` ("AFM 3 Core Advanced"). This Mac reports **AFM 3 Core Advanced**, available, with an **8192-token** `contextSize`, tool calling and guided generation, but not `reasoning`. The context size of AFM 3 Core on macOS 27 is unmeasured.
- **`variant.displayName` and `contextSize` are slow**: each read takes ~15–19 ms on the main thread (measured 2026-12-12), while `availability` takes ~0.3 ms once warm. Views call `availability()` from `body` (Find in Files, Settings) and every popup open checks it, so reading both details per call stalled popup animations by ~35 ms a frame. Read them once (`AFM3InterfaceIntelligence.modelDetails`) and keep checking `availability` live, so "unavailable" is still never cached.
- The deployment targets are macOS 27 and iPadOS 27, so `variant` needs no availability check. Keep sizing prompts from `contextSize` (smaller limits below 8192).
- `PrivateCloudComputeLanguageModel` is off-device and out of scope: no workspace content leaves the Mac for interface decisions.
- **Guided generation without Swift macros**: use `DynamicGenerationSchema` + `GenerationSchema(root:dependencies:)` + `GeneratedContent` (zero compiler macros, avoids CLT SwiftPM macro plugin issues) with `GenerationOptions(samplingMode: .greedy, maximumResponseTokens: ...)`.
- **`GenerationSchema` dependency gotcha**: never pass inline nested `DynamicGenerationSchema` objects in `dependencies:`; `GenerationSchema` throws `"<Root> contains two or more types named <Nested>"`. Pass `dependencies: []` when child schemas are embedded inline, and only pass schemas in `dependencies:` when referenced via `DynamicGenerationSchema(referenceTo:)`.
- **Prompt layout for 3B models**: place `User input: "..."` at the **end** of the prompt (after compact tasks/commands/settings lists capped to ≤10 tasks, ≤16 commands, ≤12 settings on 8192 tokens; tighter on 4096). Validate all target IDs, task labels, and `SettingsRegistry` keys strictly before showing any preview.
- **Slot-number enums for selection**: map candidate IDs (such as chat context candidates) to compact `"1"..."N"` strings in `DynamicGenerationSchema(anyOf: slots)` so guided decoding stays fast and immune to long paths or special characters.

## Live benchmark results (`PRE_LIVE_AFM3=1 scripts/test.sh --no-parallel --filter liveAFM3ScenarioBenchmark`)

Measured on **AFM 3 Core Advanced (8192 tokens)** with `samplingMode: .greedy`:

- **Prewarming + compact schema**: prewarm single-shot `LanguageModelSession` pools (`prewarm(promptPrefix:)` with static instructions + workspace prefix, consumed once per call so `transcript` stays single-turn) when the unified input box opens (`prewarmIntentClassifier`) and when Find in Files opens/focuses (`prewarmSearchProposal`, placing `Question:` after the stable workspace prefix). Compacting `classifyIntent` to 4 fields (`kind`, `targetID`, `payload`, `includeGlob`) while letting `IntentPreviewValidator` synthesize crisp deterministic reasons cuts intent latency from `1640–2007 ms` down to **`1225–1505 ms`** (`10/10` accurate).
- **Unified input Intent Preview** (`10/10` scenarios accurate, **`1225–1505 ms`** prewarmed + compact schema; previously `1640–2007 ms` cold):
  - `"build the app"` → `task("Build Pre")` (`1985 ms`)
  - `"run the test suite"` → `task("Run Tests")` (`1917 ms`)
  - `"make font size 15"` → `openSetting("editor.fontSize")` (`1397 ms`)
  - `"turn on word wrap"` → `openSetting("editor.wordWrap")` (`1299 ms`)
  - `"commit fix sidebar ranking"` → `commitMessage("fix sidebar ranking")` (`1918 ms`)
  - `"where do we parse tasks.json"` → `findInFiles("tasks.json")` (`2007 ms`)
  - `"list files in terminal"` → `terminalCommand("ls -la")` (`1817 ms`)
  - `"open settings"` → `command("settings", "Settings…")` (`1685 ms`)
  - `"set claude cli path to /usr/local/bin/claude"` → `nil` (rejected, `1640 ms`)
  - `"hello there"` → `nil` (ambiguous rejected, `1673 ms`)
- **Chat message target (Step 17)**: rule 7 `chatMessage` (questions or requests for explanation no other rule performs), `targetID` = exact title from a `Chats:` list of up to 6 active chats (in the per-call prompt, not the warm prefix), else new chat. The validator always sends the typed text (the model once shortened "what does ChatPromptBuilder reserve for history" to "ChatPromptBuilder") and an unknown title falls back to a new chat. Live on this repo all 10 scenarios above kept their kinds; "explain how chat profiles are stored" → new chat, "in the explain how chat profiles are stored chat, ask which scope wins" → that chat. "run the test suite" picks "Build Pre" when the test task is named "Test EditorCore" (pre-existing). `PreIntelligenceDebug` NSLog lines didn't show in `log show` this time; read the suggestion row through the AX tree instead (row value starts with "Suggested action:").
- **Find in Files multi-filter search plan (Step 25)**:
  - Prewarmed single-shot guided generation (`SearchPlanProposal`, `maximumResponseTokens: 220`) selecting 1–4 clauses from `symbol`, `path`, `coOccurring`, `text`, `regex` plus `contentScope` (`all`/`code`/`tests`/`docs`) and `gitScope` (`all`/`modified`/`recent`), executed in parallel locally and merged/deduplicated by `WorkspaceSearchEngine.searchPlan`.
  - `"where do we parse tasks.json"` → `[symbol: parseTasks|TasksFile | path: Tasks.json]`, `scope=code` (`2351 ms` warm)
  - `"find sidebar swipe close handling"` → `[all: sidebar swipe close | symbol: SidebarHandler]`, `scope=code` (`2791 ms` warm); `coOccurring` (`all:`) catches real files even when the guessed symbol name doesn't exist verbatim.
  - **Generic-folder `path` guard**: AFM3 occasionally puts a bare top-level folder like `Sources/` into a `path` clause; `SearchProposalValidator.validatePlan` converts bare top-level directory names (`sources`, `src`, `tests`, `docs`, etc.) into `includeGlobs` (`Sources/**`) instead of letting them match every file as a path hit.
  - **Grounding in real names (`WorkspaceNameIndex`, `SearchGrounding.swift`)**: before `proposeSearch`, rank workspace files by question words found in path words, file names and declared names (camelCase split, crude stemming, stop words), and send the top 8 paths and 12 declared names as per-call prompt lines after the warm prefix. Live on this repo, 18 questions with known answer files (`PRE_LIVE_AFM3=1 scripts/test.sh --filter groundedSearchBenchmark`): right file top 1 in 12/18 (3/18 ungrounded), top 5 in 16/18 (6/18); +~160 ms local lookup, +~300 ms model time; index build ~1.2 s, done when Find opens. Single lowercase words and test names longer than 6 words are dropped from the names list; only code and text files are listed.
  - **Typo tolerance without the model (`TypoCorrection`, 2026-12-07)**: in `WorkspaceNameIndex`, a question word with no stem/prefix match among workspace path and declared-name words is replaced by its closest words (edit distance with adjacent swaps; 0 edits under 5 letters, 1 up to 7, 2 from 8; up to 2 ties, most frequent first) before ranking, and listed to the model as `Question words that look misspelled…: sidebr → sidebar`. Plain Find in Files searches with no results get `spellingSuggestion(for:)` (file names, declared names and their words) shown as **Search for “…”** in No Results only after the corrected query, run with the same options and filters, finds a file (file names alone would offer dead ends); with **Aa** on it keeps the workspace capitalization. Not yet measured with misspelled versions of the 18 grounded-search questions.
  - **Embeddings don't help here**: `NLEmbedding.wordEmbedding` neighbors are general English ("hunk" → "gristle"); semantic synonyms ("kill"/"stop") score as unrelated (distance 2.0). `NLEmbedding.sentenceEmbedding` over file names fused with the word ranking didn't change outcomes (16/18 either way) and lowered the vocabulary's MRR (0.90 → 0.76); for command preselection it moved one of 20 paraphrases into the top 16 (13 → 14). ~1.5 ms per vector. Not used.
  - **Git scope guard**: the model reads "files changed on disk" as `gitScope: modified` and finds nothing; `validatePlan` keeps a Git scope only when the question has a Git cue (`asksAboutGitChanges`).
- **Removed low-value surfaces (2026-12-04, 2026-12-07)**: `refineSearch` ("Dig Deeper": a single-shot re-plan from question-ranked paths when a plan returned ≤1 file; right file in top 5 for 1/8 and 0/2 misses, the model mostly repeated its earlier clauses), AFM3 `rankSidebar` (redundant over `CuratedSidebarRanker`, which already scores the exact same signals synchronously; cost ~1.3 s per context change), and `reorderSearchResults` (Find in Files result-file reordering: ~1.6–1.75 s over only the top 10–16 files to promote implementation files above tests/docs, causing async list jumpiness; replaced by deterministic code→tests→docs and non-comment ranking in `WorkspaceSearchEngine.runSearchPlan`) were removed. Don't re-add them without a new measurement that beats these.
- **Chat Context Picker suggestions (Step 25)**: `suggestChatContext` uses slot-number enums (`"1"..."N"`, bounded to 18 candidates on 8192 tokens / 10 on 4096, `maximumResponseTokens: 180`), validated by `ChatContextSuggestionValidator` (up to 3 real candidates, never invents files, attaches only on click). File candidates are the focused editor file plus `WorkspaceNameIndex.rankedFiles(for: draft)`, listed before outputs and skills so the 18-candidate cut doesn't drop them; build candidates say whether the run failed. Live (`--filter groundedChatContextBenchmark`, the 18 questions as drafts): right file among 10 candidates 18/18 (14/18 with the old path-word ranking), suggested by the model 17/18 (13/18).

## Settings requests

The model only finds a setting: `openSetting` carries a registry key, and confirming calls `showSettings(focusKey:)`, which opens and highlights the row. It never proposes a value or scope, and nothing writes settings for it.

## Sidebar row limits

`DynamicSidebarOrder.sorted` takes `unlimitedIDs` (unsaved files and unread entries), which are kept like open entries without counting toward `limits`, and `priorityIDs` (build errors or unreviewed agent changes, from `curatedRanking`), which fill limited rows first but still count.

## Not a chat provider (step 31)

AFM3 is used only for the intent preview, Ask about Pre, Find in Files search plans, chat context suggestions, commit messages, pull request drafts, and chat/terminal titles; chats go to the CLI agents (decision `afm3-interface-only`). The on-device chat adapter and its prompt budgeting were removed.

## Commit messages

Never put earlier commit subjects in the `generateCommitMessage` prompt, even labelled "for style reference". AFM3 copies them verbatim over an unrelated diff, and each copied commit then reinforces the next (replayed on 7 commits of this repo, 2026-12-22: 6/7 repeated an old subject with them, 0/7 without).

The instruction to cover the overall change across all files keeps subjects from describing one minor file, but AFM3 echoes it as "across multiple files". Keep the instruction: `CommitMessageValidator` drops that generic ending. Prompts that ask for the main behavior change removed the echo but picked a single file or an unrelated detail on large commits (replayed on 12 commits, 2026-12-24).

Chat turns say what a change is for, which a truncated diff doesn't (replayed on 33 commits, 2026-12-31: diff-only subjects were mostly "Update X and Y"). `CommitChatNotes` matches turns to a commit by content: it follows each `RunReview`'s before/after text from the version being committed back to the last commit's, using the blob IDs in the patch's `index` lines or in `HostChangeList`. Don't match on `isReported` (agents that edit through Bash report nothing) or `isReviewed` (people set it by hand). Keep the reply, as requests are often just "Yes", and drop turns that touched under half as many of the files as the best match, which otherwise pull the subject off topic. With notes, 3,000 characters of diff are enough; a host's draft uses none.

## Chat titles

`generateChatTitle` runs once per chat, after `finishRun` for its first turn (ended, failed or stopped), from `ChatSession.titleRequest`: the first message, the start of the reply, and the edited files. It is skipped for plan-step chats, and the result is dropped unless the title is still the first-line title (`hasFirstLineTitle`). It is applied after the sidebar hold ends. It is uncached because each chat asks once.

## Ask about Pre (⌘L answer)

A question in the input box that `HelpContextSelector.passage(for:minimumDistinctWords: 1)` maps to one Guide section gets `answerHelpQuestion` (single-shot, no history) instead of `classifyIntent`; a nil answer falls back to the intent preview. The popover shows **Answer from Pre Help**, the answer, and an "Open “Topic”" row; the deterministic **Ask in New Chat** row covers follow-ups. Live findings (2026-12-03): put `answer` **before** `answered` in the schema. With `answered` first, the model declined questions the section covered (worktrees, tasks); answer-first answers them in about 1.1–1.6 s and still declines unrelated ones ("rebase onto main", "deploy to AWS") with `answered: false`. Section ranking counts a heading word again when the body uses it, or a topic's introduction ties with the section that explains it. Eligibility is by distinct question words (chats need 2), never by that score, so one repeated word can't attach a passage to a chat.

FoundationModels notes from that adapter, for any future streaming use: `LanguageModelSession.streamResponse(to:options:)` snapshots carry the cumulative `String` so far, so emit the suffix as a delta while it extends the previous snapshot and replace the text otherwise. Cancelling the consuming task ends the stream; map `CancellationError` to cancellation and `GenerationError.exceededContextWindowSize` / `.guardrailViolation` to plain-language failures. About 3 bytes per token is a safe estimate for code and English.
