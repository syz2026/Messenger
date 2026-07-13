# ReplyLocal — Technical Report

**ReplyLocal** drafts replies to text messages using language models running
**entirely on-device**. It ships as two apps built on one shared Swift package:
a **macOS** app integrated with the Messages app (reads `chat.db`, inserts the
chosen draft into the compose field) and an **iOS** app (paste / share-sheet /
screenshot input, copy or `sms:` composer hand-off). No message content ever
leaves the device on either platform.

- **Platforms:** macOS 14+ (validated on macOS 26, Apple Silicon) · iOS 26
- **Language:** Swift 6, SwiftUI
- **Inference:** Apple Foundation Models (system model) and MLX + `mlx-swift-lm`
  Gemma (4-bit), behind one `ReplyGenerator` protocol; deterministic mock for
  no-Metal builds and tests
- **Persistence/IO:** GRDB (read-only SQLite), Hugging Face model cache
- **Distribution:** SwiftPM + `Scripts/bundle.sh` (macOS); xcodegen +
  `ReplyLocalIOS.xcodeproj` (iOS)

---

## 1. Repository unification

This repository is the merge of two previously separate projects:

- `OnDevice_AI_Text_Reply_macOS` — the macOS Messages assistant plus a thin iOS
  companion (engine ladder, share extension).
- `OnDevice_AI_Text_Reply_iOS` — a standalone iOS MVP (screenshot OCR + review
  UI, streaming multi-draft tone UX, model download lifecycle, 44 XCTests),
  hard-wired to Gemma 4 E2B via its own MLX service.

The standalone repo was subtree-merged (histories preserved via
`--allow-unrelated-histories`), then deduplicated:

| Concern | Survivor | What was folded in from the standalone iOS MVP |
|---|---|---|
| Tones / modifiers / sampling | `ReplyLocalCore` `DraftTypes` | Per-tone temperature overrides; modifier display metadata; `gemmaMultiDraft` budget (320 tokens, repetition penalty 1.05); `Draft.isEdited` |
| Prompting | `ReplyLocalCore` `PromptBuilder` | Single-pass **multi-draft** system/user prompts (sentinel-separated options) |
| Output parsing | — (new in Core) | `DraftParser`: sentinel split with numbered-list and labeled-list fallback, marker/quote stripping, case-insensitive dedupe, streaming-safe |
| OCR parsing | — (new in Core) | `RecognizedLine`, `ConversationParser` (alignment-based who-said-what, chrome filter, confidence ≥ 0.3), `ParsedConversation` + bridge into `ConversationContext` |
| Thermal policy | — (new in Core) | `ThermalGuard` token caps (serious → 160, critical → 96) |
| Model lifecycle | `ReplyLocalCore` `ModelStorage`/`HuggingFaceModelDownloader` | Essential-file integrity check (config/weights/tokenizer/chat template) and a fail-fast disk-space pre-check |
| MLX inference | `ReplyLocalInference` `MLXReplyGenerator` | Single-pass multi-draft strategy; tone-adjusted sampling; explicit `prepare()` for onboarding |
| iOS app | `ios/ReplyLocalMobile` | Input capture (paste + PhotosPicker + ImageIO downsampling), Vision OCR, screenshot review step, streamed multi-draft cards with tone selector/modifier chips/inline edit, onboarding + model-prepare step, privacy manifest, app icon |
| Dropped as duplicates | — | The standalone `MLXLLMService`, `ModelConfig`/`ModelManager`/`ModelState` (HubApi download path), `BackupExclusion`, its `Tone`/`Draft`/`PromptBuilder`/`GenerationParameters`/`ConversationContext`, and the thin companion views (`MobileDraftCard`, old root) |

The standalone app's `increased-memory-limit` entitlement was intentionally not
carried over: the merged iOS app's in-process tier is the compact 1B model,
which fits a phone's jetsam budget without it (and free-team signing keeps
working). The entitlement is only relevant if the E2B tier is ever enabled
on-phone.

---

## 2. Design goals

| Goal | How it's met |
|------|--------------|
| **Privacy-first (on-device)** | All inference is local (Foundation Models / MLX). A test asserts zero outbound network requests during generation (NFR-2). The Messages DB is opened **read-only**; screenshots are OCR'd on-device and user-reviewed before drafting. |
| **Runs on modest hardware** | Memory-tiered model selection; an 8 GB Mac defaults to the ~1 GB Compact model; iPhones use the OS system model when available and the compact tier otherwise, with a jetsam-aware preflight. |
| **Never auto-sends** | The macOS app only *inserts* a draft (recipient-guarded); the iOS app only copies or pre-fills a composer. The human always sends. |
| **Graceful degradation** | macOS: works without Full Disk Access (paste) and without Accessibility (clipboard). iOS: engine ladder FM → MLX compact → demo, each with an actionable banner. |
| **Responsive UI** | All database and model work runs off the main thread; drafts stream token-by-token. |

---

## 3. Architecture

```
ReplyLocalCore        (library)      domain logic, ingestion, generation, vision parsing, safety
  ├─ Models           DomainModels, ModelTier, MemoryAdvisor, SystemMemory,
  │                   ModelStorage (+ essential-file verification),
  │                   ModelDownloader (+ disk pre-check), ThermalGuard
  ├─ Ingestion        MessageStore (protocol), ChatDBMessageStore (GRDB),
  │                   AttributedBodyDecoder, AppleDate, ManualContext
  ├─ Generation       DraftTypes, ReplyGenerator (protocol; generate/unload/prepare),
  │                   PromptBuilder (per-draft + multi-draft), DraftParser,
  │                   MockReplyGenerator
  ├─ Vision           RecognizedLine, ConversationParser, ParsedConversation
  ├─ Handoff          DraftHandoff (protocol), RecipientGuard
  └─ Permissions      Permissions (FDA + Accessibility probing)

ReplyLocalInference   (opt-in)       MLXReplyGenerator — real Gemma via MLX
ReplyLocalFM          (library)      FoundationModelReplyGenerator (system model)
ReplyLocalApp         (executable)   macOS SwiftUI app (AppState, views, hotkey, inserters)
ios/ReplyLocalMobile  (xcodegen)     iOS SwiftUI app (MobileAppState, capture/review/drafts)
ios/ReplyLocalShare   (xcodegen)     share extension (inline URL or token-bound pasteboard)
MLXSmoke              (CLI)          headless inference verification / cache warming
ReplyLocalTests       (CLI)          custom assertion harness (no XCTest needed)
```

### Protocol-driven seams

- **`MessageStore`** — conversation access; `ChatDBMessageStore` (live
  `chat.db`) or mocks.
- **`ReplyGenerator`** — `DraftRequest` → stream of `DraftEvent`s. Implemented
  by `MLXReplyGenerator`, `FoundationModelReplyGenerator`, and
  `MockReplyGenerator`; `prepare()` (default no-op) lets onboarding trigger the
  MLX download/load explicitly.
- **`DraftHandoff`** — macOS insert path (`AccessibilityInserter` /
  `ClipboardInserter`), recipient-guarded.

### Conditional compilation

`Package.swift` reads `REPLYLOCAL_ENABLE_MLX`: when set it adds the MLX
dependencies, `ReplyLocalInference`, `MLXSmoke`, and the `MLX_ENABLED` flag;
without it the macOS app builds with the Command Line Tools alone and uses the
mock. The iOS project (`project.yml`) instead pins MLX as a direct project
dependency and compiles `MLXReplyGenerator.swift` into the app target
(`#if canImport`-gated), keeping `Package.swift` CLT-friendly.

---

## 4. Generation strategies

**Per-draft passes (Foundation Models, and MLX when `count == 1`).** A fresh
session per draft with temperature jitter and a variation hint so drafts and
regenerations differ. FM output is cumulative-snapshot streamed and mapped to
token deltas.

**Single-pass multi-draft (MLX, `count > 1`) — from the iOS MVP.**
`PromptBuilder.multiDraftSystemPrompt` asks for exactly N options separated by
a `###` sentinel line and includes a literal format example. The stream is fed
through `DraftStreamParser`, which re-runs the full `DraftParser` split/clean/
dedupe pass only when a token introduces a newline and otherwise appends cheap
prefix deltas to the open segment:

- new segments open the next draft index (`draftStarted`) and close the
  previous one (`draftFinished` with authoritative text);
- the open segment emits prefix deltas (`token`); the parser's cleaning
  (marker/quote stripping, dedupe) can rewrite earlier text, so every index is
  finished with the final parse at end of stream — consumers replace text on
  `draftFinished`;
- the token budget is raised to the multi-draft budget
  (`SamplingParameters.gemmaMultiDraft`, 320 tokens) and then thermally capped
  (`ThermalGuard`), and sampling temperature honors per-tone overrides.

If a small model ignores the sentinel, `DraftParser` falls back to numbered
lists and labeled headers such as `Option 1:` / `**Draft 2:**`. The stream
parser uses that same winning split strategy for its open tail and freezes
deltas while a numbered/labeled header may still be forming, so fallback headers
never leak into draft cards.

This is ~N× faster than N passes and matches the behavior the standalone iOS
app validated (build + 44/44 tests, simulator-verified UI).

---

## 5. Platform apps

### 5.1 macOS (`ReplyLocalApp`)

Unchanged in structure from the pre-merge report: `AppState` (@MainActor)
orchestrates off-main `chat.db` reads (GRDB, read-only: plain live open, then a
percent-escaped `immutable=1` URI, then a snapshot copy fallback,
`AttributedBodyDecoder` for macOS 26 typedstream bodies),
generation through the selected tier's generator, and hand-off through
`RecipientGuard` + `AccessibilityInserter`/`ClipboardInserter`. Global hotkey
⌘⇧R drafts for the conversation focused in Messages and auto-inserts the top
draft (never sends). Model tiers (compact/efficient/balanced), `MemoryAdvisor`
recommendation, resumable checksummed downloads — now also verified for
essential files (config/weights/tokenizer/chat template) before a tier is
marked installed, with a fail-fast disk-space pre-check. When an installed
snapshot is usable, `MLXReplyGenerator` loads it directly via
`ModelConfiguration(directory:)`; the HF-cache registry path remains the
fallback, avoiding a second on-disk copy of weights for app-managed installs.
Generate is disabled with a hint when the selected real tier is not installed,
and direct calls return a clear download-required error instead of starting
generation. Removing a tier cancels and drains any in-flight generation, unloads
the live generator for that tier, then deletes the model.

### 5.2 iOS (`ios/ReplyLocalMobile`)

The merged app combines the standalone MVP's UX with the companion's engine
architecture:

**Engine ladder (memory-first, fixed at launch):**
1. **Apple Foundation Models** — system model out-of-process; no weights, app
   memory stays UI-sized; per-draft passes.
2. **MLX Gemma 3 1B compact** — iPhones without Apple Intelligence but with a
   Metal-3 GPU (gated up-front: MLX aborts uncatchably from C++ otherwise);
   jetsam-aware preflight, MLX cache/limits capped, single-pass multi-draft,
   unloaded on backgrounding and after 2 minutes idle.
3. **Demo generator** — anything else (e.g. Simulator without host AI).

**Flows:** paste/type → drafts; share-sheet / `replylocal://draft?text=…` →
drafts (inbox intake replaces the navigation stack, deduplicated); screenshot →
ImageIO downsample (≤ 4096 px, EXIF-corrected) → Vision OCR
(`ScreenshotTextExtractor`, single-resume continuation, language correction
off) → `ConversationParser` (alignment-based sender attribution, chrome filter,
confidence ≥ 0.3, same-bubble merge) → **mandatory review step** (edit text,
reassign Them/Me/Not sure, delete rows) → drafts. Draft cards stream in with
stable identities, tone selector + modifier chips regenerate, inline edit marks
`isEdited` so streamed updates never clobber user text, hand-off is Copy or the
`sms:&body=` composer.

**Onboarding:** privacy explainer for everyone; the Gemma engine adds an
explicit, user-initiated model step driven by `ReplyGenerator.prepare()` — the
same MLX loader the generator uses, so exactly one on-disk copy of the weights
(no parallel download path), with size disclosure up front and a skip option
(first generation then downloads with a visible notice).

**Signing:** no entitlements; free personal teams work. Short shared text rides
inline in the URL; long text uses a token-bound pasteboard item, with the App
Group inbox as an opportunistic same-token fallback.

`ParsedConversation` (the editable OCR-side conversation) bridges into the
chat.db-shaped `ConversationContext` before `DraftRequest`: blanks are skipped
(no bare "Them:" lines in prompts), unknown senders conservatively map to
incoming, and the synthesized conversation is marked manual so it can never be
an insert target.

---

## 6. Concurrency model

Swift 6 strict concurrency on both platforms (the merged iOS app moved from the
standalone's Swift 5/minimal mode to the project's Swift 6 mode). `AppState` /
`MobileAppState` are `@MainActor`; `chat.db` and model work run off-main;
`MLXReplyGenerator` is an actor with load coalescing and an unload generation
counter (an unload racing an in-flight load makes the load discard its result);
view-models are `@MainActor @Observable` and cancel in-flight generations when
screens disappear or the scene leaves `.active` (no Metal work from the
background — iOS kills apps for that).

---

## 7. Testing

XCTest isn't available with the Command Line Tools, so the suite is an
executable harness: **`swift run ReplyLocalTests` — 586 checks, 0 failures**
(run on this machine; the FM checks execute live when Apple Intelligence is
available).

Coverage now includes the suites ported from the standalone iOS repo's 44
XCTests, converted to the harness:

- `DraftParserTests` — 13 groups: sentinel splitting, marker/bullet/quote and
  smart-quote stripping, case-insensitive dedupe (before the cap), numbered-list
  fallback, partial streaming, maxDrafts cap, CRLF, sentinel-only input, tone
  propagation.
- `VisionParsingTests` — OCR parser (alignment→sender, centered=unknown,
  top-to-bottom ordering, chrome filter, confidence boundary, same-sender
  merge) and `ParsedConversation` (latestIncoming fallbacks, isEmpty,
  fromIncomingText, bridge order/direction/blank-skip/manual marking, prompt
  integration).
- `MultiDraftTests` — multi-draft system/user prompts (sentinel, exact count,
  tone + ordered modifiers, transcript + placeholder, regeneration hint),
  sampling presets and per-tone temperature overrides, `ThermalGuard` caps by
  injected thermal state, `ModelStorage.verifyEssentialFiles` fixtures, modifier
  chip metadata.
- Pre-existing suites: decoder, ingestion, permissions, model tiers/advisor/
  storage/checksums, mock generation + prompt builder, FM helpers (+ live
  generation when available), recipient guard, and the **NFR-2 network trap**
  (zero outbound requests during a full generation pass).

The iOS app target is compile-checked with
`xcodebuild -project ReplyLocalIOS.xcodeproj -scheme ReplyLocalMobile -destination 'generic/platform=iOS' -derivedDataPath .xcbuild-ios -skipMacroValidation -skipPackagePluginValidation CODE_SIGNING_ALLOWED=NO build`.
`MLXSmoke [tier] [--drafts N]` remains the headless real-inference smoke test on macOS.

---

## 8. Key engineering decisions & lessons (carried forward)

- **Main-thread database I/O was the highest-impact macOS bug** — a multi-GB
  `chat.db` snapshot copy on the main actor presented as a watchdog "crash".
  All DB work is `Task.detached`.
- **Memory tiering is essential on 8 GB Macs**; OOM/jetsam kills are
  uncatchable, so prevention (sizing + preflight + idle unload) beats handling.
- **From the standalone iOS campaign:** Vision's completion handler + thrown
  error could double-resume a continuation (rewritten to no-handler form);
  Hub's background URLSession crashes on data tasks (foreground session with
  per-file resume); full-resolution photos must be downsampled before OCR;
  streamed draft cards must never shrink mid-stream (trim only at the end);
  actor-reentrant loads must coalesce; and the chat template file must be part
  of install verification or every generation throws `missingChatTemplate`.
- **Deployment hygiene:** ad-hoc signing resets TCC grants across rebuilds; a
  stable identity avoids re-granting.
- **Diagnostics without telemetry:** append-only local breadcrumbs + fatal-
  signal handlers on both platforms. Normal breadcrumb writes run asynchronously
  on a serial queue and rotate `diagnostics.log` to `diagnostics.log.old` above
  2 MB; signal and uncaught-exception paths still write synchronously to the raw
  file descriptor, reopened after rotation so crash context follows the live log.

---

## 9. Known constraints & future work

- **macOS:** ad-hoc signing resets FDA per rebuild (adopt a stable identity /
  notarization); `ChatDBMessageStore` now tries a plain read-only live
  `chat.db` open first, then a percent-escaped
  `file:...?mode=ro&immutable=1` URI, then a full snapshot copy — GRDB 7.11.1
  never sets `SQLITE_OPEN_URI`, but the immutable URI works because Apple's
  system SQLite is compiled with `SQLITE_USE_URI` (confirmed via
  `PRAGMA compile_options`); because immutable connections skip locking, a
  query can either fail mid-read or succeed with a point-in-time-stale view
  while Messages is actively writing (acceptable for drafting context) — a
  failed immutable-mode query triggers one rebuild via the snapshot path
  (concurrent callers funnel through a single in-flight copy rather than each
  paying for one), logged through `Diagnostics.log`; `balanced` (E4B) is the
  largest tier the MLX registry ships today.
- **iOS:** replying inside an existing Messages thread is Copy + paste
  (platform limit; a keyboard extension is the possible future path); free-team
  installs expire after 7 days; the E2B tier on-phone would need the
  increased-memory entitlement + paid team; OCR sender attribution is
  alignment-based and the chrome filter is English-centric (mitigated by the
  mandatory review step); model download progress is indeterminate (the MLX
  loader doesn't surface byte progress — an explicit progress bar would need
  the Core downloader wired to the MLX cache layout).
- **Both:** thermal caps apply to the whole multi-draft pass, so the last
  draft can truncate under serious/critical thermal state (by design); style
  personalization from sent messages and per-contact tone defaults remain v1.0
  ideas.
