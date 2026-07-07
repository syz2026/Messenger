# ReplyLocal for Mac (MVP v0.1)

Private, on-device AI reply drafting integrated with the macOS **Messages** app.
ReplyLocal reads your conversations from the local Messages database, drafts
2-4 contextual replies **entirely on your Mac**, and inserts the chosen draft into
the Messages compose field for you to review and send. No message content ever
leaves the device.

This repository implements the MVP (v0.1) vertical slice from
[`PRD_OnDevice_AI_Text_Reply_macOS.md`](PRD_OnDevice_AI_Text_Reply_macOS.md):
read `chat.db` -> draft on-device with Gemma 4 -> insert into Messages, with
manual and global-hotkey triggers.

## Status & important build note

- The app is **fully buildable and runnable today with the Swift Command Line Tools** (no full Xcode required).
- **Real Gemma inference (MLX) requires full Xcode.** MLX compiles Metal kernels at
  build time, and the Metal toolchain ships only with Xcode (not the Command Line
  Tools). So by default the app uses a deterministic, on-device **sample generator**
  (`MockReplyGenerator`) that exercises the entire pipeline (streaming, tones,
  regenerate, insert). Flip on real on-device Gemma with one flag once Xcode is
  installed - see [Real on-device inference](#real-on-device-inference-mlx).
- Target platform: **macOS 26 (Tahoe), Apple Silicon**. On Tahoe, message text lives
  in `message.attributedBody` (a legacy typedstream blob), which ReplyLocal decodes.

## Requirements

- Apple Silicon Mac, macOS 14+ (developed/validated on macOS 26.2).
- Swift 6 toolchain (Command Line Tools are enough for the default build).
- For real Gemma inference and notarized distribution: full **Xcode** + an Apple
  Developer ID.

## Build & run

```bash
# Build everything (debug)
swift build

# Run the test suite (XCTest/swift-testing aren't in the CLT, so tests are an executable)
swift run ReplyLocalTests

# Build, bundle, and ad-hoc sign a runnable ReplyLocal.app
CONFIG=release Scripts/bundle.sh
open dist/ReplyLocal.app
```

On first launch you'll see onboarding: a privacy explainer, the model step
(recommended tier based on your memory), and guided permissions.

### Grant permissions

ReplyLocal is **not sandboxed** (required to read `chat.db` and use Accessibility),
so it ships as a directly-distributed Developer ID app per the PRD. Grant these in
**System Settings > Privacy & Security** (the app deep-links you there):

- **Full Disk Access** (PERM-1): read conversations from `~/Library/Messages/chat.db`
  (read-only). Without it, use the manual paste fallback.
- **Accessibility** (PERM-3): insert a draft into the Messages compose field.
  Without it, ReplyLocal copies the draft to your clipboard.

> TCC ties grants to the app's code signature. With ad-hoc signing the grant may
> reset across rebuilds; sign with a stable local identity via
> `CODESIGN_IDENTITY="Apple Development: you@example.com" Scripts/bundle.sh` to
> avoid re-granting.

### Using it

- **Flow B (in-app):** pick a conversation in the sidebar -> *Generate replies* ->
  edit/regenerate -> *Insert* (or *Copy*).
- **Flow C (global hotkey):** open a conversation in Messages, press **Cmd-Shift-R**,
  and ReplyLocal drafts replies for that focused conversation.
- Tone presets (Warm, Casual, Professional, Concise, Funny, Apologetic, Firm),
  one-tap modifiers (Shorter, Longer, More formal, Add emoji), and a translate field.

## Real on-device inference (MLX)

This links [`ml-explore/mlx-swift-lm`](https://github.com/ml-explore/mlx-swift-lm)
and swaps in `MLXReplyGenerator`, which loads Gemma 4 (E2B/E4B/12B via
`LLMRegistry`) and generates drafts on-device. Weights download on first generation
(into the Hugging Face cache).

Requires **full Xcode** plus the **Metal toolchain** (MLX compiles Metal shaders;
plain `swift build` cannot, so the MLX path uses `xcodebuild`):

```bash
# One-time: install the Metal toolchain component
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
  xcodebuild -downloadComponent MetalToolchain

# Build + bundle + sign the real-inference app.
# bundle.sh detects REPLYLOCAL_ENABLE_MLX and builds via xcodebuild
# (-skipMacroValidation), embedding mlx-swift_Cmlx.bundle/default.metallib.
REPLYLOCAL_ENABLE_MLX=1 CONFIG=release Scripts/bundle.sh
open dist/ReplyLocal.app
```

You can verify inference headlessly with the bundled CLI:

```bash
.xcbuild/Build/Products/Release/MLXSmoke efficient
# -> [MLXSmoke] DRAFT (warm): Yes, I'm still on for 7pm! ...
```

> **Memory:** Gemma 4 E2B (4-bit) is ~3.6 GB. On an 8 GB Mac, close memory-heavy
> apps (especially the iOS Simulator — `xcrun simctl shutdown all`) before the first
> generation, or the model load will thrash swap. With headroom, a draft generates
> in a few seconds.

## iOS app (ReplyLocal for iPhone)

An iOS companion app lives in `ios/` and targets **iOS 26**. iOS sandboxing
forbids reading `chat.db` or filling another app's compose field, so the flow
is: **paste or share** the message in, drafts stream on-device, then **Copy**
(paste into your Messages thread) or **Messages** (opens a new-message composer
pre-filled via `sms:&body=`).

Inference picks the best engine for the device (memory-first ladder):

1. **Apple Foundation Models** (iPhone 15 Pro+ with Apple Intelligence): the
   system model runs in an OS-managed process — no weights to download, app
   memory stays at UI size (tens of MB), 3 drafts per generate.
2. **MLX Gemma 3 1B compact** (older iPhones with an A14+/Metal-3 GPU): runs
   in-process (~1 GB while active; one-time download) with a jetsam-aware
   memory preflight, 1 draft x 120 tokens per generate (Regenerate for
   alternatives), and the model is freed on backgrounding / after 2 min idle.
3. **Demo generator** on hardware that can run neither (and in the Simulator
   without host Apple Intelligence).

The share extension passes the selected text **inline in the URL**
(`replylocal://draft?text=…`), so the app needs **no entitlements** — automatic
signing works on a **free personal team** (App Groups, which free teams cannot
provision, are used only opportunistically).

```bash
# Generate the Xcode project (xcodegen reads project.yml)
xcodegen generate

# Compile-check without signing
xcodebuild -project ReplyLocalIOS.xcodeproj -scheme ReplyLocalMobile \
  -destination 'generic/platform=iOS' -derivedDataPath .xcbuild-ios \
  CODE_SIGNING_ALLOWED=NO build

# Deploy to your iPhone: open the project in Xcode, pick your device, Run.
# (One-time: Xcode > Settings > Accounts > add your Apple ID; enable
#  Developer Mode on the iPhone. A free personal team works — apps expire
#  after 7 days and need a re-run from Xcode.)
open ReplyLocalIOS.xcodeproj
```

The share extension (`ReplyLocalShare`) accepts shared text from any app,
drops it in the App Group inbox, and opens ReplyLocal to draft immediately.

## Architecture

```
Sources/
  ReplyLocalCore/            # Pure, unit-tested logic (no MLX, no UI) — shared macOS + iOS
    Ingestion/               # ChatDBMessageStore (GRDB, read-only), AttributedBodyDecoder, ManualContext
    Generation/              # ReplyGenerator protocol, PromptBuilder, Tone/Draft types, MockReplyGenerator
    Handoff/                 # DraftHandoff protocol, RecipientGuard (FR-15)
    Models/                  # ModelTier, MemoryAdvisor, ModelStorage, HuggingFaceModelDownloader
    Permissions/             # PermissionsManager (FDA/Accessibility status, settings deep links)
  ReplyLocalInference/       # MLXReplyGenerator (macOS; only built with REPLYLOCAL_ENABLE_MLX=1)
  ReplyLocalFM/              # FoundationModelReplyGenerator (Apple system model, iOS 26/macOS 26)
  ReplyLocalApp/             # macOS SwiftUI app: AppState + windows, menu bar, onboarding, settings, AX/clipboard inserters, hotkey
ios/
  ReplyLocalMobile/          # iOS SwiftUI app (paste/share -> drafts -> Copy / sms: composer)
  ReplyLocalShare/           # Share extension (App Group hand-off to the app)
  Shared/                    # ShareInbox (App Group), compiled into both iOS targets
Tests/ReplyLocalTests/       # Executable test runner + fixtures
Scripts/bundle.sh            # Assemble + sign the macOS .app
project.yml                  # xcodegen spec for ReplyLocalIOS.xcodeproj
Resources/                   # macOS Info.plist, entitlements (App Sandbox off)
```

Services are protocol-driven (per PRD risk R2) so the `chat.db` reader, generator,
and hand-off can be swapped (real vs. mock) without touching the rest of the app.

## What's covered (MVP) vs. deferred (v1.0)

**Implemented:** FR-1/2/3 (model tiering, resumable checksummed download, switch/remove),
FR-4/6/7 (read conversations, context assembly, manual fallback), FR-8/9/11/12
(on-device draft generation, tones, regenerate/edit, streaming), FR-13/15 (insert +
recipient guard), FR-19 (AI labeling); NFR-1/2/3/4/12 (on-device, no egress,
read-only DB, local-only storage + one-click delete, offline); PERM-1/3.

**Deferred to v1.0:** proactive `chat.db` watcher (FR-5), send-with-confirmation via
Apple Events (FR-14, PERM-2), on-device safety filter (FR-18), style personalization
applied to real model (FR-17), notifications (PERM-4), pure no-Dock menu-bar agent,
and a notarized Developer ID release.

## Privacy

All drafting runs locally. The Messages database is opened **read-only** and never
modified. An automated test (`NFR-2`) asserts that a full generation pass makes zero
network requests. Local data (models, style examples, drafts, settings) can be
removed in one action from **Settings > Privacy**.

## License / model use

Gemma 4 is Apache-2.0; honor the Gemma Prohibited Use Policy. ReplyLocal augments
Apple Messages and never edits or deletes your message history.
