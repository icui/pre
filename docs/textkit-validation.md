# TextKit 2 validation

## Repeating the comparison

The Mac launch arguments below were removed in step 3, when the Mac editor moved to TextKit 2. Only the iPad sample remains, for step 41. Replace `unicode` with `large` or `long` for the other samples.

```sh
scripts/launch-ipad-sim.sh build/PreiPad.app -PreTextKit unicode
```

The Mac commands were `open "build/Pre Dev.app" --args -PreTextKit unicode`, adding `-PreBaseline YES` for FileBuffer.

Each launch generates a Swift file in the app's temporary directory. The first line contains a 180-character string (30,000 in the long sample). Two unresolved references surround 500 rows of code or 50,000 in the large sample. Unicode rows include emoji with modifiers, a combining accent, Japanese and Arabic. The baseline uses FileBuffer with wrapping enabled. The prototypes share LineIndex, SyntaxHighlighter and UTF-16 search. Both mark literal `missing` tokens as fixed diagnostics.

Wait for the report above the editor or read `PreProbe.txt` in the app's temporary directory. Check the engine after editing and scrolling, undo and the selected UTF-16 range (209, 7 or 30029, 7 for long). The color count covers token applications across the entire run. The file also records cumulative validation callbacks after opening and undo, then separate counts for each scroll and Find. For each scroll, synchronous callbacks occur during the request and forced display. Deferred callbacks run between the end of that request and the probe resuming on the main actor. Each row gives the furthest UTF-16 end offset validated during the step, the request time, the excess pause and process RSS immediately before the request and after resumption.

The probe subtracts the requested 30 ms sleep from the actual elapsed pause. The result includes scheduling delays and any other main-thread work. It estimates how late the probe resumed, without attributing the entire delay to coloring. The on-screen maximum is the longest excess pause across all 20 steps. Final RSS is sampled after Find. FileBuffer uses a different highlighter and has no TextKit 2 callback. Use Resize, scroll to the top and check that wrapped continuations have no numbers. Use Next and Diagnostic to visit both ends. Replace a selected word and undo.

## Measurements

Apple M3, macOS 27.2.1, iPad Pro 13-inch (M5) simulator on iPadOS 27.3. One launch per cell. Opening starts after generation and includes file reading through the first forced layout. Type and scroll are the upper middle samples for 12 single-character insertions and 20 successive 120-point scrolls. Opening, typing and request times measure synchronous work in milliseconds including requested display updates. These exclude event delivery and presentation delays. RSS measures whole-process resident memory in MiB. The baseline includes file decoding and revision tracking that the prototype omits. Simulator figures include UIKit and simulator overhead. Use these as screening measurements.

### Original comparison

These release measurements predate direct storage reads and explicit visible text redraw on Mac. The original probe omitted delays between requests and sampled memory only after navigation. Its scroll figures cannot establish responsiveness, and the final RSS includes any memory still resident after the validation burst. Mac window 798 × 886 points. Simulator in landscape.

| Sample | Editor | Open (ms) | Type (ms) | Synchronous request (ms) | RSS after Find (MiB) |
|---|---|---:|---:|---:|---:|
| Large | Mac FileBuffer | 115.3 | 2.9 | 0.1 | 127 |
| Large | Mac TextKit 2 | 101.0 | 7.0 | 15.5 | 210 |
| Large | iPad simulator | 83.2 | 7.8 | 7.9 | 293 |
| Long | Mac FileBuffer | 95.1 | 10.2 | 0.4 | 118 |
| Long | Mac TextKit 2 | 87.3 | 6.6 | 0.3 | 123 |
| Long | iPad simulator | 64.7 | 8.1 | 11.3 | 419 |
| Unicode | Mac FileBuffer | 133.6 | 1.5 | 3.3 | 126 |
| Unicode | Mac TextKit 2 | 97.4 | 5.6 | 4.6 | 130 |
| Unicode | iPad simulator | 68.0 | 10.9 | 12.0 | 297 |

## Mac follow-up

The original comparison did not isolate TextKit 2. It repeatedly bridged the storage string in the prototype, and a fast scroll request could leave drawing for a later frame. The 150,175 token applications included setup, edits, scrolling and navigation. That total alone cannot identify repeated work or attribute it to scrolling.

The revised probe reads `storage.mutableString` directly and reuses one reference throughout each gutter draw. Both Mac paths explicitly invalidate the visible text rectangle before the same forced display. The measurements still include each editor’s own highlighting and gutter implementation. They do not measure presented frame times.

On the 50,000-row sample, the prototype resumed **5.72 to 5.80 seconds late after scroll request 7** in three fresh release launches. That was the longest delay in every prototype run. The baseline resumed 2.10 to 5.11 ms late at the same step. The table gives medians across three launches per editor. Request time summarizes the 20 synchronous calls in each run. The adjacent column measures the extra wait after the seventh call alone.

| Editor | Open (ms) | Type (ms) | Request (ms) | Step 7 excess pause (ms) | RSS before step 7 (MiB) | RSS after step 7 (MiB) | RSS after Find (MiB) |
|---|---:|---:|---:|---:|---:|---:|---:|
| Mac FileBuffer | 116.2 | 2.9 | 0.1 | 3.12 | 127 | 127 | 127 |
| Mac TextKit 2 prototype | 105.5 | 3.6 | 14.0 | 5,758.19 | 128 | 213 | 213 |

Before step 7, process memory was similar. During that step the prototype gained 84 to 89 MiB per run. Its RSS remained at the elevated level through Find. The final sample describes the process after the burst and cannot establish typical editing memory use.

The three prototype traces agreed. Opening accounted for 145 callbacks and edits through undo added 12. Each of the first seven scroll requests ran seven callbacks synchronously. Between requests seven and eight, another **49,809 callbacks** ran, reaching UTF-16 offset 1,297,643 near the end of the file. Step 7 accounted for 149,448 of the 150,175 token applications. Each remaining scroll ran one callback. Find added 45. All six runs restored the initial text prefix on undo and selected the expected diagnostic. All three prototype runs still reported TextKit 2.

The delay and RSS increase coincided with deferred validation. The section below identifies the cause.

## Step-7 burst: cause and fix

A stack captured during the burst ran from `Numbers.draw` through `drawNumbers` into `enumerateTextLayoutFragments`, and from there into the validator. The prototype's own gutter caused the burst, not NSTextView. The gutter enumerated from the viewport start without `.ensuresLayout` and stopped only once a fragment's `layoutFragmentFrame.minY` passed the gutter height. Past the laid-out region, unlaid frames never advanced, so the walk went to the end of the document. In step 7 it visited 49,857 fragments, creating, laying out and coloring each one. Afterwards every fragment existed, so later scrolls cost one callback and RSS stayed high.

Ablation on the large sample, one launch each:

- With the gutter disabled, the pause was 5.4 ms and RSS 124 MiB.
- With coloring disabled, the burst still took 688 ms and RSS reached 205 MiB. Coloring 50,000 fragments accounted for most of the 5.8 s, and creating the fragments for the rest.

The gutter now stops at `viewportRange.endLocation` and enumerates that bounded range with `.ensuresLayout`. The probe also reports gutter fragments for each scroll step. A display link records frame gaps across the 20 scroll steps: the longest gap and the count over 25 ms. A gap marks main-thread stalls at 60 Hz, so one missed frame shows as 33.3 ms. Neither path measures presented frames.

Release build, Apple M3, macOS 27.2.1. Large sample, medians across three launches per editor. Unicode and long, one launch each.

| Sample | Editor | Open (ms) | Type (ms) | Request (ms) | Max excess pause (ms) | Longest frame gap (ms) | Gaps > 25 ms | RSS after Find (MiB) |
|---|---|---:|---:|---:|---:|---:|---:|---:|
| Large | Mac FileBuffer | 113.7 | 2.8 | 0.1 | 4.8 | 16.7 | 0 | 127 |
| Large | Mac TextKit 2, unbounded gutter | 109.9 | 3.9 | 13.4 | 5,871.8 | 5,917.9 | 12 | 219 |
| Large | Mac TextKit 2, bounded gutter | 103.4 | 3.6 | 3.3 | 5.3 | 33.3 | 4 | 129 |
| Unicode | Mac FileBuffer | 150.0 | 1.7 | 2.7 | 13.3 | 62.4 | 9 | 122 |
| Unicode | Mac TextKit 2, bounded gutter | 126.3 | 4.0 | 3.4 | 4.4 | 33.3 | 4 | 131 |
| Long | Mac FileBuffer | 91.2 | 9.8 | 0.1 | 7.3 | 16.7 | 0 | 119 |
| Long | Mac TextKit 2, bounded gutter | 87.5 | 3.5 | 0.2 | 4.7 | 16.7 | 0 | 123 |

With the fix, TextKit 2 has no burst and memory matches FileBuffer.

- **Large:** each scroll takes about 3 ms of viewport layout and coloring, and 4 of about 37 frames miss one vsync. FileBuffer misses none. Disabling the gutter leaves the same residual, so it belongs to TextKit 2 viewport layout plus coloring.
- **Unicode:** FileBuffer does worse, with nine gaps up to 62 ms.
- **Long:** TextKit 2 types faster, and neither editor misses frames.

The probe forces a synchronous display after each programmatic scroll. Trackpad scrolling, which lays out during the display cycle, still needs a check at the Mac.

**Recommendation:** nothing measured here requires keeping TextKit 1 on Mac. Moving FileBuffer to TextKit 2 means rewriting the gutter, scroll-to-offset and syntax coloring on viewport APIs. Every walk over layout fragments must be bounded by the viewport range, or it will repeat this burst. Remove the TextKit 1 paths once that port lands rather than keeping both engines. Before deciding, check trackpad scrolling on the large sample by hand, and the iPad in step 41.

## Interaction checks

All nine original runs restored the leading `let` on undo and selected the expected first diagnostic. Both prototypes still reported TextKit 2 via `textLayoutManager` after those operations. FileBuffer reported TextKit 1. On Mac, typing over the selection, ⌘Z, ⌘↑, Next, Diagnostic and Resize left the first diagnostic correctly aligned as line one grew from three visual rows to four. Accessibility reported the second `missing` at UTF-16 offset 17,229. ⌘F kept focus on the text area. Use the inline search field until workspace Find is wired.

In Device Hub with the debug build, keyboard input replaced the selection, touch Undo restored it, and taps on Resize, Next and Diagnostic returned to the first issue. A downward drag showed a single line number for the two-row first line and a red 2 aligned with the selected diagnostic. Syntax colors were visible on both platforms. The prototype has a limited palette and literal search. It does not exercise integrated saves, task results or composition with an input method.

For step 41, repeat on hardware with a physical keyboard, touch selection and scrolling. Check the long-line memory spike and input feel. Simulator process memory cannot establish device memory pressure.

## Ported Mac editor (step 3)

FileBuffer now runs on TextKit 2 and the TextKit 1 paths are gone. These figures come from the step 10 probe's FileBuffer path on the large sample, measured just before the Mac probe was removed. Release build, Apple M3, macOS 27.2.1. TextKit 1 was rebuilt from the previous commit and measured the same day under the same conditions. Three launches each.

| Editor | Wrap | Open (ms) | Type (ms) | Request (ms) | Max excess pause (ms) | Gaps > 25 ms | RSS after Find (MiB) |
|---|---|---:|---:|---:|---:|---:|---:|
| TextKit 1 | on | 119.1–119.3 | 2.4–3.0 | 0.1–0.2 | 4.2–10.7 | 0 | 127, 127, 157 |
| TextKit 1 | off | 116.4–119.3 | 2.2–2.3 | 0.1 | 3.3–11.7 | 0 | 127 |
| TextKit 2 | on | 122.6–136.3 | 2.9–3.1 | 2.8–3.2 | 4.6–15.0 | 3–5 | 134–140 |
| TextKit 2 | off | 115.8–124.0 | 5.0–6.3 | 2.8–2.9 | 5.8–7.0 | 3–5 | 135–138 |

The TextKit 2 wrap row predates the final coloring change (coloring after viewport layout instead of through the validator). The no-wrap row is the final code. Scroll pauses stay far under 50 ms. RSS is 7–13 MiB above TextKit 1, about the 10 MiB limit. The per-step trace shows TextKit 2 at 130–131 MiB before the first scroll and 137 MiB after it, then flat. Ablations (two launches each): without coloring, 132–133 MiB; without the gutter or the surface redraws, unchanged. Coloring stays bounded at about 49 fragments per viewport layout.

### What the port had to work around

- **Word wrap off.** TextKit 2 lays out the whole document whenever the text container is wider than the text view. The old setup used an infinite container and a horizontally resizable view, and took 676 ms to attach and about 190 ms per keystroke on 50,000 rows. The container now always tracks the view, and without wrap the view is as wide as the widest line (`LineIndex.widestColumns`). That gives 1.5 ms to attach and 1.3 ms per keystroke.
- **Coloring.** `renderingAttributesValidator` runs only when a fragment is created, during layout, and `invalidateRenderingAttributes` doesn't bring it back. Colors therefore come from the fragments the viewport places (`configureRenderingSurfaceFor`, overridable on `NSTextView` from macOS 27), applied in `textViewportLayoutControllerDidLayout`.
- **Redraw.** Changing rendering attributes (syntax colors, bracket highlights) doesn't redraw a fragment that is already drawn, inside or outside layout, and neither does `invalidateLayout`. Marking the text view's subviews for display does (`NSTextView.redisplayTextSurfaces`). This happens only when an on-screen fragment's colors actually change.

### Read-only views (step 3)

Diffs, patches, terminal history, chat replies and chat tables moved to TextKit 2 in the same step, so Pre has no TextKit 1 text view left. TextKit 2 stacks `NSTextTable` cells vertically, so chat tables now put cells on tab stops and wrap them with Core Text. Checked in Pre Dev: split diff rows with wrapped lines stay aligned, change and Find highlights draw in diffs and terminal history, chat tables wrap long cells and Copy rebuilds them, quote bars and equations show, and no view logged a switch to TextKit 1.
