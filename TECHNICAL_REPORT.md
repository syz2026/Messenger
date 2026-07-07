# ReplyLocal — Technical Report

**ReplyLocal** is a macOS application that drafts replies to your iMessage/SMS
conversations using a **Gemma language model running entirely on‑device** via
Apple's MLX framework. It reads the local Messages database, builds a prompt from
the recent conversation, generates candidate replies, and places a chosen draft
into the Messages compose field for you to review and send. No message content
ever leaves the machine.

- **Platform:** macOS 14+ (developed/run on macOS 26, Apple Silicon / arm64)
- **Language:** Swift 6 (strict concurrency), SwiftUI
- **Inference:** MLX + `mlx-swift-lm`, Gemma (4‑bit quantized)
- **Persistence/IO:** GRDB (read‑only SQLite), Hugging Face model cache
- **Distribution:** Swift Package Manager; `.app` assembled + ad‑hoc signed by `Scripts/bundle.sh`

---

## 1. Design goals

| Goal | How it's met |
|------|--------------|
| **Privacy‑first (on‑device)** | All inference is local (MLX). A test asserts zero outbound network requests during generation (NFR‑2). The Messages DB is opened **read‑only**. |
| **Runs on modest hardware** | Memory‑tiered model selection; an 8 GB Mac defaults to the ~1 GB "Compact" model. A pre‑flight memory check prevents loads that would be killed. |
| **Never auto‑sends** | The app only *inserts* a draft into the compose field; the user presses Return. A recipient‑safety guard blocks inserting into the wrong conversation. |
| **Graceful degradation** | Works without Full Disk Access (manual paste) and without Accessibility (clipboard fallback). |
| **Responsive UI** | All database and model work runs off the main thread. |

---

## 2. Architecture

The code is split into a pure, testable **core library** and a thin **SwiftUI app**,
with **real inference isolated** in an opt‑in module so the project still builds
without the Metal toolchain.

```
ReplyLocalCore        (library)      domain logic, ingestion, generation protocol, safety
  └─ Models           DomainModels, ModelTier, MemoryAdvisor, SystemMemory,
                      ModelStorage, ModelDownloader
  └─ Ingestion        MessageStore (protocol), ChatDBMessageStore (GRDB),
                      AttributedBodyDecoder, AppleDate, ManualContext
  └─ Generation       DraftTypes, ReplyGenerator (protocol), PromptBuilder,
                      MockReplyGenerator
  └─ Handoff          DraftHandoff (protocol), RecipientGuard
  └─ Permissions      Permissions (FDA + Accessibility probing)
  └─ Diagnostics      crash/breadcrumb logging

ReplyLocalApp         (executable)   SwiftUI GUI + macOS integration
  └─ Models           AppState (orchestrator), ModelManager
  └─ Views            MainWindow, ConversationList, DraftingPane, DraftCard,
                      TonePicker, Settings, Permissions, ModelDownload,
                      Onboarding, ManualInput, MenuBarContent, PrivacyBadge
  └─ Handoff          AccessibilityInserter, ClipboardInserter, MessagesApp
  └─ Hotkey           GlobalHotkey (Carbon RegisterEventHotKey)

ReplyLocalInference   (opt‑in)       MLXReplyGenerator — real Gemma via MLX
MLXSmoke              (CLI)          headless inference verification / cache warming
ReplyLocalTests       (CLI)          custom assertion harness (no XCTest needed)
```

### Protocol‑driven seams
Three protocols decouple the app from concrete implementations, which is what
makes the core testable and the MLX dependency optional:

- **`MessageStore`** — read access to conversations. Implemented by
  `ChatDBMessageStore` (live `chat.db`) and mocked in tests.
- **`ReplyGenerator`** — turns a `DraftRequest` into a stream of `DraftEvent`s.
  Implemented by `MLXReplyGenerator` (real) and `MockReplyGenerator` (default /
  no‑Metal builds).
- **`DraftHandoff`** — inserts a draft into Messages. Implemented by
  `AccessibilityInserter` with `ClipboardInserter` as a fallback.

### Conditional compilation
`Package.swift` reads `REPLYLOCAL_ENABLE_MLX`. When set, it adds the MLX
dependencies, the `ReplyLocalInference` target, the `MLXSmoke` CLI, and defines
the `MLX_ENABLED` compilation flag. Without it, the app builds with the Command
Line Tools alone and uses `MockReplyGenerator`. This keeps the project buildable
and unit‑testable in environments without full Xcode.

---

## 3. Key subsystems

### 3.1 Message ingestion (`ChatDBMessageStore`)
- Opens `~/Library/Messages/chat.db` **read‑only** with GRDB. The app never writes
  to the database (NFR‑3).
- If the live (WAL‑mode) database can't be opened, it falls back to a temporary
  read‑only **snapshot copy**.
- `recentConversations(limit:)` returns the most recent threads (latest message
  per chat); `context(forChat:depth:)` assembles the last *N* turns with sender
  attribution for the prompt.
- **`AttributedBodyDecoder`** extracts plain text from the macOS 26
  `attributedBody` blob (a legacy `NSArchiver` "typedstream" that
  `NSKeyedUnarchiver` cannot read), using a bounds‑safe port of the well‑known
  `streamtyped` heuristic. It returns `nil` (never crashes) on unparseable blobs.
- **`AppleDate`** converts Messages' nanoseconds‑since‑2001 timestamps with
  overflow guards.

### 3.2 On‑device inference (`MLXReplyGenerator`)
- Loads a 4‑bit Gemma model from the Hugging Face cache via MLX and streams tokens
  through `ChatSession`, surfacing `DraftEvent`s (`draftStarted` → `token …` →
  `draftFinished`).
- **Load‑coalescing:** concurrent `generate()` calls share a single in‑flight load
  `Task` instead of each starting a separate (memory‑doubling) load.
- **Generation guard:** an `unload()` that races an in‑flight load bumps a
  generation counter so the completing load discards its result instead of
  resurrecting a freed model.
- **`PromptBuilder`** formats the system/user prompt from the conversation
  context, tone, optional style examples, and modifiers (e.g. translate),
  clamping inputs defensively.

### 3.3 Model tiers & memory management
`ModelTier` defines three tiers, each mapped to a real entry in MLX's
`LLMRegistry`:

| Tier | Model | ~Size | Recommended for |
|------|-------|------:|-----------------|
| `compact` | Gemma 3 1B (QAT 4‑bit) | ~1.0 GB | 8 GB Macs (default) |
| `efficient` | Gemma 4 E2B (4‑bit) | ~3.6 GB | 12–16 GB |
| `balanced` | Gemma 4 E4B (4‑bit) | ~6.9 GB | 16 GB+ (top tier shipped) |

- **`MemoryAdvisor`** recommends the highest tier that fits the machine's unified
  memory and constrains the user's selectable set.
- **`SystemMemory`** reports reclaimable memory (free + inactive + purgeable) via
  `host_statistics64`; **`MLXReplyGenerator`** runs a pre‑flight check and throws a
  friendly `insufficientMemory` error rather than letting the OS jetsam‑kill the
  process.
- MLX's buffer cache and memory limit are capped on load; the model is
  **unloaded after a period of inactivity** (and on "Delete all data") to free RAM
  (NFR‑10).

### 3.4 Hand‑off & safety
- **`AccessibilityInserter`** uses the Accessibility API (`AXUIElement`) to place
  the draft in the Messages compose field. **`ClipboardInserter`** is the fallback
  when Accessibility is denied.
- **`RecipientGuard` (FR‑15)** compares the focused Messages conversation's title
  to the intended recipient (by display name and/or phone digits, with
  minimum‑length matching to avoid false positives) and **blocks insertion on a
  mismatch** so a draft can't land in the wrong chat. The app never sends.

### 3.5 Permissions
`PermissionsManager` probes **Full Disk Access** by attempting to `open()` the
Messages DB (distinguishing *denied* from *not‑found* via `errno`) and checks
**Accessibility** via `AXIsProcessTrusted()`. Each permission is requested in
context with plain‑language rationale, and the app degrades gracefully if declined.

### 3.6 Diagnostics
`Diagnostics` writes timestamped breadcrumbs to
`~/Library/Logs/ReplyLocal/diagnostics.log` and installs handlers for uncaught
exceptions and fatal signals. Writes are serialized and use an append‑only file
descriptor so logging can never crash the app on an I/O error. Breadcrumbs trace
each ingestion/generation step (`chatdb: open/querying`, `context: querying
off‑main`, `generate start`, `MLX load/generate`), which makes field issues
diagnosable without any telemetry leaving the device.

---

## 4. End‑to‑end data flow

```
Full Disk Access granted
   │
   ▼
AppState.refresh()  ──(Task.detached, off main thread)──►  ChatDBMessageStore
   │                                                          recentConversations()
   ▼
conversation list (published to UI on @MainActor)
   │  user selects a conversation (or pastes text) and hits Generate
   ▼
AppState.generate()
   │  (off main thread) ─► context = store.context(forChat:depth:)   // chat.db read
   │                       PromptBuilder → DraftRequest
   ▼
ReplyGenerator.generate(request)  ──►  AsyncThrowingStream<DraftEvent>
   │  (MLX: load model → ChatSession.streamResponse, ×3 drafts)
   ▼
drafts rendered live in DraftCardView
   │  user picks one → Insert
   ▼
RecipientGuard.evaluate() ──► AccessibilityInserter / ClipboardInserter ──► Messages compose field
```

Flow C (global hotkey ⌘‑Shift‑R) automates the top of this pipeline for the
conversation currently focused in Messages, then auto‑inserts the top draft
(still never sends).

---

## 5. Concurrency model

The project builds in **Swift 6 strict‑concurrency** mode, so cross‑actor data
races are compile errors. Key points:

- `AppState` is `@MainActor`; all `@Published` UI state is mutated only on the main
  actor.
- **All `chat.db` work runs off the main thread** via `Task.detached`, with results
  published back on the main actor. `MessageStore` and the domain models are
  `Sendable`, so they cross the actor boundary safely. (This is the fix for the
  "freezes/crashes when reading Messages" class of bug — see §8.)
- `MLXReplyGenerator` is an `actor`; inference runs off the main actor and streams
  events back.
- Refresh requests are coalesced so window `onAppear` + `didBecomeActive` can't
  stack concurrent database loads.

---

## 6. Build & deployment

- **Core/app/tests (no Metal):** `swift build` / `swift run ReplyLocalTests`.
- **Real inference (Metal):** MLX compiles Metal kernels, which only `xcodebuild`
  can do. `Scripts/bundle.sh` therefore uses `xcodebuild` when
  `REPLYLOCAL_ENABLE_MLX=1`, then assembles the `.app`:
  - the executable → `Contents/MacOS/`,
  - resource bundles (notably `mlx-swift_Cmlx.bundle` containing
    `default.metallib`) → **`Contents/Resources/`** — required, because MLX's
    metallib loader searches the main bundle's `resourceURL`.
  - ad‑hoc code signing with `Resources/ReplyLocal.entitlements`.
  - `XCB_SETTINGS` hook to lower compiler memory on RAM‑constrained machines
    (`-Onone`, incremental) when needed.
- **Install:** the signed `.app` is copied to `/Applications`. The user grants
  Full Disk Access and Accessibility in System Settings.

> **Signing note:** the build is ad‑hoc signed, so each rebuild produces a new code
> hash and macOS TCC no longer honors the previous Full Disk Access grant. After a
> rebuild, FDA must be re‑granted (remove + re‑add the app). Using a stable signing
> identity would make the grant persist across rebuilds — a recommended future step.

---

## 7. Testing

XCTest/swift‑testing aren't available with the Command Line Tools, so the suite is
a small executable harness (`Tests/ReplyLocalTests`) with **102 checks**, covering:

- memory‑advisor tier recommendations and headroom limits;
- model‑tier catalog integrity and storage (install marker / size / remove);
- checksum vectors; prompt construction; mock generation (count, tone diversity,
  regenerate);
- **regression tests** for previously‑found crashes (negative regeneration nonce,
  negative `maxTurns`, recipient‑guard false positives);
- **NFR‑2:** a network trap asserting on‑device generation makes **zero** outbound
  requests.

`MLXSmoke` provides an out‑of‑GUI smoke test of real inference (download → load →
generate), also used to warm the model cache.

---

## 8. Key engineering decisions & lessons

- **Main‑thread database I/O was the highest‑impact bug.** Reading `chat.db`
  (including a multi‑GB snapshot copy on a live DB) synchronously on the main
  thread froze the UI into a watchdog force‑quit that *looked* like a crash but
  left no crash report. Moving both the conversation‑list read (`refresh`) and the
  per‑conversation context read (`generate`) off the main thread resolved it.
- **Memory tiering is essential on 8 GB Macs.** The original default model
  OOM‑killed the process; adding the ~1 GB Compact tier plus a pre‑flight check and
  idle unloading made generation reliable. OOM/jetsam kills are uncatchable
  (SIGKILL), so prevention (sizing) beats handling.
- **Deployment hygiene matters.** A stale copy of the app lingering in
  `/Applications` (while fixes were deployed elsewhere) caused the app to *appear*
  unfixed. The project now installs a single copy to `/Applications`.
- **Diagnostics without telemetry.** Local breadcrumbs + signal handlers made it
  possible to localize failures on a user's machine without sending any data off
  device.

---

## 9. iOS companion app (ReplyLocal for iPhone)

The `ios/` directory adds an iPhone app (iOS 26, iPhone 15 Pro+) built on the
same `ReplyLocalCore`, with the platform differences dictated by iOS sandboxing:

| Capability | macOS app | iOS app |
|---|---|---|
| Read conversations | `chat.db` via Full Disk Access | Not possible — paste or share sheet |
| Inference | MLX + Gemma (in‑process, tiered) | Engine ladder: Apple Foundation Models → MLX Gemma 1B compact (older phones) → demo |
| Hand‑off | Accessibility ⌘V into Messages | Copy, or `sms:&body=` pre‑filled composer |
| Trigger | In‑app + global hotkey | In‑app + share extension (text inline in `replylocal://draft?text=`; no entitlements needed) |

**Older iPhones (no Apple Intelligence).** The app falls back to the compact
Gemma 3 1B (QAT 4‑bit) via MLX, compiled into the iOS app target with MLX
pinned as a direct project dependency (so `Package.swift` and the CLT/mac test
flow stay MLX‑free). Memory/performance guardrails: an up‑front **Metal‑3 GPU
gate** (MLX aborts uncatchably from C++ on unsupported GPUs — found by a forced
engine test in the Simulator, which crashed pre‑fix and degrades gracefully
post‑fix), a **jetsam‑aware preflight** (`os_proc_available_memory`), MLX cache
capped at 16 MB and allocations at min(45% of RAM, 1.6 GB), **1 draft × 120
tokens** per generate, and the model is **unloaded on backgrounding and after
2 minutes idle**.

**Memory model — the reason for Foundation Models.** The system on‑device model
runs in an OS‑managed process: the app ships and downloads **no weights**, holds
**no KV cache or Metal buffers**, and its process memory stays at UI size
(~tens of MB). There is nothing to preflight, tier, or unload — the memory
management that dominated the macOS effort (§8) is handled by the OS. When Apple
Intelligence is unavailable (`SystemLanguageModel.default.availability`), the
app degrades to the deterministic demo generator with an actionable banner.

**Structure.** `Sources/ReplyLocalFM/FoundationModelReplyGenerator.swift`
implements the shared `ReplyGenerator` protocol (per‑draft
`LanguageModelSession`s, cumulative‑snapshot → token‑delta streaming,
temperature jitter + variation hints across drafts, guardrail/context‑window
error mapping). `ios/ReplyLocalMobile` is the SwiftUI app (`MobileAppState`
reuses `ManualContext`, tones, modifiers, style examples);
`ios/ReplyLocalShare` is a share extension that drops shared text into the App
Group inbox and opens the app. `project.yml` (xcodegen) generates
`ReplyLocalIOS.xcodeproj`; validation builds run
`xcodebuild -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO` with
derived data isolated in `.xcbuild-ios/`.

---

## 10. Known constraints & future work

- **Ad‑hoc signing resets FDA on every rebuild** — adopt a stable (self‑signed or
  Developer ID) identity so the grant persists; enables notarization too.
- **Snapshot copy of a live `chat.db`** can be large/slow; opening the database
  with SQLite `immutable=1` (read‑only, no snapshot) would avoid the copy entirely.
- **`balanced` (Gemma 4 E4B) is the top tier** because the MLX registry currently
  ships no larger Gemma; add higher‑quality tiers as they become available.
- **Per‑row participant lookups** in `recentConversations` could be batched.
- **iOS:** device deployment uses free‑team signing (7‑day expiry); replying
  inside an existing Messages thread requires Copy + paste (platform limit — a
  custom keyboard extension is the possible future path); share‑sheet auto‑open
  of the host app is best‑effort by design.
- Optional: richer style‑learning from the user's sent messages; per‑contact tone
  defaults.
