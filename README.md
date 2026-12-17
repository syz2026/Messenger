# ReplyLocal

Private, on-device AI reply drafting for **macOS Messages** and **iPhone**.
ReplyLocal turns an incoming message into 2-4 tone-controllable reply drafts,
generated **entirely on your device** — no accounts, no telemetry, no cloud
inference, and no auto-send path anywhere in the binaries.

## ReplyLocal Qwen 0.2.0 for Mac

The Qwen build uses Qwen3.5-0.8B with a native llama.cpp and Metal backend.
It can draft offline, follow a private direction, and discard stale replies
when you switch conversations. Settings shows which training run is installed.

- **Build with an existing export** using `Scripts/bundle-qwen.sh /path/to/release`.
  The script checks the model, signs the app and runs two synthetic conversations
  before replacing the previous build in `dist/`.
- **Train a model** using the [FarmShare guide](Training/README.md).
  Qwen4-35B-A3B creates and reviews synthetic replies. The student trains until
  validation loss plateaus or it reaches the epoch limit. Only the selected
  checkpoint is exported. No private messages or model weights are stored in Git.
- **Try the interface without weights** using the default Swift build below.
  The Qwen bundle has a separate app identity. Existing installations keep their settings.

### Other builds

- **macOS** also supports memory-tiered Gemma models through MLX. Both native
  Mac builds support manual drafting, optional read-only Messages access and
  a global shortcut (⌘⇧R). You always control sending.
- **iOS app** — iOS sandboxing forbids reading `chat.db`, so input arrives by
  **paste/typing**, the **share sheet**, or a **conversation screenshot** (read
  on-device with Apple Vision OCR, then confirmed/edited by you). Drafts stream
  in with tone presets and quick modifiers; hand-off is Copy or a pre-filled
  `sms:` composer.

> This repo previously lived as two projects (`OnDevice_AI_Text_Reply_macOS` and
> a standalone `OnDevice_AI_Text_Reply_iOS`). They are now merged: one shared
> `ReplyLocalCore`, one iOS app combining the best of both (screenshot OCR +
> review UI + multi-draft tone UX from the standalone app; the engine ladder and
> share extension from the companion). The standalone repo's history is preserved
> in this repository's merge history. Product specs:
> [`PRD_OnDevice_AI_Text_Reply_macOS.md`](PRD_OnDevice_AI_Text_Reply_macOS.md) and
> [`PRD_OnDevice_AI_Text_Reply_iOS.md`](PRD_OnDevice_AI_Text_Reply_iOS.md).

## Inference engines

| Platform | Engine | Model | Notes |
|---|---|---|---|
| macOS | llama.cpp and Metal | Qwen3.5-0.8B | Bundled Q8_0 text model trained on synthetic replies. Build from a verified export. |
| macOS | MLX (opt-in build) | Gemma, memory-tiered | `compact` Gemma 3 1B QAT 4-bit (~1 GB, default on 8 GB Macs) · `efficient` Gemma 4 E2B 4-bit (~3.6 GB, 12 GB+) · `balanced` Gemma 4 E4B 4-bit (~6.9 GB, 16 GB+). `MemoryAdvisor` picks the largest tier that fits. |
| macOS / iOS | Apple Foundation Models | system on-device model | Where Apple Intelligence is available: no weights to download, app memory stays UI-sized. |
| iOS (no Apple Intelligence) | MLX in-process | Gemma 3 1B QAT 4-bit | Jetsam-aware preflight, Metal-3 GPU gate, freed on backgrounding/idle. All requested drafts are generated in **one sentinel-separated pass** (fast). |
| anywhere without a model | Demo generator | deterministic mock | Exercises the full pipeline (streaming, tones, regenerate) with zero downloads; also the CLT-only macOS default. |

Multi-draft generation uses a single pass with `###` sentinels between options
(`PromptBuilder.multiDraft*` + `DraftParser`) on MLX — roughly N× faster than one
generation per draft. Foundation Models keeps per-draft passes with temperature
jitter and variation hints.

## Requirements

- **macOS app:** Apple Silicon Mac, macOS 14+ (validated on macOS 26). The
  default (mock-generator) build and the test suite need only the **Swift
  Command Line Tools**. Packaging Qwen also needs Python 3.10+ and a trained export. Real MLX inference needs full **Xcode** + the Metal
  toolchain.
- **iOS app:** Xcode + [XcodeGen](https://github.com/yonas/XcodeGen)
  (`brew install xcodegen`), iOS 26 device. Signs on a **free personal team**
  (no entitlements needed; short share text can ride inline, and long text uses
  a token-bound pasteboard carrier with opportunistic inbox fallback).

## Build & run — macOS

```bash
# Build everything (debug, mock generator, CLT is enough)
swift build

# Run the test suite (XCTest isn't in the CLT, so tests are an executable)
swift run ReplyLocalTests

# Build, bundle, and ad-hoc sign a runnable ReplyLocal.app
CONFIG=release Scripts/bundle.sh
open dist/ReplyLocal.app
```

Real on-device Gemma (requires full Xcode; MLX compiles Metal kernels):

```bash
# One-time: install the Metal toolchain component
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
  xcodebuild -downloadComponent MetalToolchain

REPLYLOCAL_ENABLE_MLX=1 CONFIG=release Scripts/bundle.sh
open dist/ReplyLocal.app

# Headless inference smoke test / cache warming; bundle.sh builds MLXSmoke too
# Usage: MLXSmoke [tier] [--drafts N] (default 1; clamps to 1...4)
.xcbuild/Build/Products/Release/MLXSmoke compact --drafts 3
```

Grant **Full Disk Access** (read conversations; else paste manually) and
**Accessibility** (insert into the compose field; else clipboard fallback) in
System Settings when onboarding deep-links you there. Rebuilding with
`Scripts/bundle.sh` ad-hoc signs a new binary identity — if Insert stops working
after a rebuild, remove and re-add `/Applications/ReplyLocal.app` under
**Privacy & Security → Accessibility**.

> **Memory:** on an 8 GB Mac the app recommends (and defaults to) the ~1 GB
> Compact tier — Gemma 3 1B QAT 4-bit. The Gemma 4 tiers need 12 GB+ of unified
> memory to load without thrashing.

## Build & run — iOS

```bash
# Generate the Xcode project (xcodegen reads project.yml)
xcodegen generate

# Compile-check without signing
xcodebuild -project ReplyLocalIOS.xcodeproj -scheme ReplyLocalMobile \
  -destination 'generic/platform=iOS' -derivedDataPath .xcbuild-ios \
  -skipMacroValidation -skipPackagePluginValidation \
  CODE_SIGNING_ALLOWED=NO build

# Deploy: open in Xcode, pick your iPhone, Run. A free personal team works
# (7-day expiry). One-time device setup: enable Developer Mode on the iPhone.
open ReplyLocalIOS.xcodeproj
```

In the app: onboarding (privacy explainer; iPhones on the in-process Gemma
engine also get a one-time ~1 GB model download step) → paste text or pick a
screenshot → confirm what OCR read → streamed drafts with tones/modifiers →
Copy or open Messages.

> The `com.apple.developer.kernel.increased-memory-limit` entitlement is **not**
> used: the compact 1B tier fits a phone's jetsam budget without it (that
> entitlement is only needed if the larger E2B tier is ever enabled on-phone,
> which also requires a paid developer account).

## Architecture

```
Sources/
  ReplyLocalCore/            # Pure, unit-tested logic (no MLX, no UI) — shared macOS + iOS
    Ingestion/               # ChatDBMessageStore (GRDB, read-only), AttributedBodyDecoder, ManualContext
    Generation/              # ReplyGenerator protocol, PromptBuilder (per-draft + multi-draft),
                             # DraftParser (sentinel split), Tone/Draft types, MockReplyGenerator
    Vision/                  # RecognizedLine, ConversationParser (OCR → who-said-what),
                             # ParsedConversation (+ bridge into ConversationContext)
    Handoff/                 # DraftHandoff protocol, RecipientGuard (FR-15)
    Models/                  # ModelTier, MemoryAdvisor, ModelStorage (+ integrity check),
                             # HuggingFaceModelDownloader (+ disk pre-check), ThermalGuard
    Permissions/             # PermissionsManager (FDA/Accessibility status, settings deep links)
  ReplyLocalInference/       # MLXReplyGenerator (single- and multi-draft strategies;
                             # macOS builds it with REPLYLOCAL_ENABLE_MLX=1, iOS compiles it directly)
  ReplyLocalQwen/            # In-process GGUF decoding, cancellation and reply checks
  ReplyLocalFM/              # FoundationModelReplyGenerator (Apple system model, iOS 26/macOS 26)
  ReplyLocalApp/             # macOS SwiftUI app: AppState, windows, menu bar, onboarding,
                             # settings, AX/clipboard inserters, global hotkey
ios/
  ReplyLocalMobile/          # iOS SwiftUI app: input capture (paste/screenshot), Vision OCR,
                             # screenshot review, streamed multi-draft UI, onboarding, settings
  ReplyLocalShare/           # Share extension (short inline URL or tokenized clipboard intent)
  Shared/                    # Token-bound share handoff + opportunistic App Group inbox
Tests/ReplyLocalTests/       # Executable test runner (591 checks) + fixtures
Training/                    # Synthetic distillation, validation, Slurm jobs and export
Scripts/bundle-qwen.sh       # Verify, sign and exercise the local Qwen app
Scripts/bundle.sh            # Assemble + sign the macOS .app
project.yml                  # xcodegen spec for ReplyLocalIOS.xcodeproj
Resources/                   # macOS Info.plist, entitlements (App Sandbox off)
```

Services are protocol-driven so the `chat.db` reader, generator (mock / MLX /
Foundation Models), and hand-off can be swapped without touching the rest of
the app.

## Privacy

All drafting runs locally. The Messages database is opened **read-only** and
never modified. An automated test (NFR-2) asserts that a full generation pass
makes zero network requests — it traps every `URLProtocol` request, proves the
trap works with a positive control, then drives the pipeline end to end on the
mock generator (the engine-agnostic path; the MLX and Foundation Models engines
are not exercised by that test).

The only outbound requests ReplyLocal itself ever makes are model-weight
downloads from `huggingface.co` (`ModelDownloader`), and they only happen when
you install a tier. Note for anyone auditing the built binary: MLX builds link
`swift-huggingface`, whose `InferenceProviders/InferenceClient` embeds the
string `https://router.huggingface.co` — that is HF's *hosted* inference
endpoint, and it shows up in `strings` output. ReplyLocal never references
`InferenceClient`; it is unreachable dependency code, not a code path. Screenshots are OCR'd on-device and the user
reviews exactly what was read before anything reaches the model. Local data
(models, style examples, drafts, settings) can be removed in one action from
**Settings → Privacy** on macOS. The bundled Qwen model stays in the app until you remove the app itself.

## What's covered (MVP) vs. deferred (v1.0)

**Implemented:** model tiering + resumable checksummed download + integrity
verification + switch/remove; conversation ingestion (macOS) and paste/share/
screenshot capture (iOS); on-device multi-draft generation with tones,
modifiers, regenerate, inline edit, streaming; insert with recipient guard
(macOS) and copy/`sms:` hand-off (iOS); AI labeling; thermal-aware token caps;
on-device-only guarantees with a no-network test.

**Deferred to v1.0:** proactive `chat.db` watcher, send-with-confirmation via
Apple Events, on-device safety filter, style personalization applied to the
real model, notifications, keyboard extension, translation UI on iOS, notarized
Developer ID release.

## License / model use

The Qwen package includes the student model license and the llama.cpp and GRDB
notices. See the [training guide](Training/README.md) for the model sources and
versions. Gemma builds download weights separately under the terms of the
selected model. ReplyLocal never edits or deletes your message history.
