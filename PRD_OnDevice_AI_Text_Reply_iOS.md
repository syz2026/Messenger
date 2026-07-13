# PRD: On-Device AI Text Reply Assistant for iOS

| Field | Value |
|---|---|
| **Product (working name)** | ReplyLocal |
| **Platform** | iOS (iPhone), iPadOS secondary |
| **Document status** | Draft v1.0 |
| **Last updated** | 2026-06-27 |
| **Author** | Stephen Zhang |
| **Core model** | Gemma 4 E2B (open weights, Apache 2.0), on-device inference |
| **Document audience** | Engineering, design, and downstream AI build agents |

> **Reading note for AI agents:** Requirements are uniquely IDed (`FR-*`, `NFR-*`, `CON-*`). Each functional requirement has explicit acceptance criteria. Section 5 (Platform Reality) constrains everything else — read it before implementing any flow.

---

## 1. Summary

ReplyLocal is an iOS app that drafts replies to incoming text messages using a large language model that runs **entirely on the user's device**. No message content ever leaves the phone. The user brings an incoming message into the app (via screenshot, share sheet, or paste), and the app returns 2–4 reply drafts the user can tune by tone, then copy or insert into their messaging app.

Inference runs locally on the open-weights **Gemma 4 E2B** model, which is multimodal (text + image), Apache-2.0 licensed, and explicitly engineered for on-device execution (~2.3B effective parameters via Per-Layer Embeddings). Running a vision-capable model on-device lets the app read a conversation **screenshot** directly — sidestepping iOS restrictions that block apps from reading the Messages database.

The core value proposition: **AI reply drafting with zero cloud dependency** — private, free to run, and available offline.

---

## 2. Problem statement

People spend significant time drafting routine replies — confirming plans, declining politely, replying to work pings, matching a friend's tone, or composing a message in a second language. Existing AI reply tools almost all send message content to a cloud server, which is:

- a **privacy problem** (intimate conversations leave the device),
- a **cost problem** (per-token API fees, subscriptions),
- a **connectivity problem** (no offline use), and
- a **trust problem** (users hesitate to paste personal chats into a remote AI).

On-device inference removes all four. The constraint is that it must run well within a phone's compute, memory, and battery budget — which is now feasible with models like Gemma 4 E2B.

---

## 3. Goals and non-goals

### 3.1 Goals (G)

- **G1 — Privacy by architecture.** 100% of message-content inference happens on-device. No message text or image is transmitted off the device for inference.
- **G2 — Useful drafts.** Generate context-appropriate, tone-controllable reply drafts that users send (with or without edits) the majority of the time.
- **G3 — Low friction.** Get from "I have a message to answer" to "draft ready to paste" in ≤ 3 taps and ≤ 5 seconds on supported hardware.
- **G4 — Offline-first.** Full core functionality with airplane mode on, after the one-time model download.
- **G5 — Trustworthy by default.** Nothing is ever sent automatically; the human always reviews and presses send in their own messaging app.

### 3.2 Non-goals (NG)

- **NG1 — Auto-sending or auto-replying.** The app never sends messages on the user's behalf. (Also infeasible on iOS — see §5.)
- **NG2 — Reading the user's full message history.** iOS does not permit programmatic access to the Messages/SMS database; the app only sees content the user explicitly provides.
- **NG3 — Cloud inference / hybrid fallback in v1.** No server-side model. (Optional, opt-in, clearly-labeled cloud mode is a future consideration, not v1.)
- **NG4 — A full standalone messaging client.** ReplyLocal augments existing messaging apps; it does not replace iMessage/SMS.
- **NG5 — Multi-user accounts / sync.** No account system in v1; the app is local and anonymous.

---

## 4. Target users and personas

| Persona | Description | Primary need |
|---|---|---|
| **Privacy-conscious Priya** | Avoids cloud AI for personal data; uses Signal/iMessage. | Drafting help that provably never leaves her phone. |
| **Busy professional Marco** | High message volume, wants polite/concise replies fast. | Speed and tone control for routine replies. |
| **Second-language Sofia** | Texts in a non-native language daily. | Fluent, natural phrasing and quick translation. |
| **Neurodiverse / accessibility user Alex** | Finds tone and social phrasing effortful. | Suggested phrasings and tone calibration. |

Primary launch persona: **Priya** (privacy is the wedge that on-device uniquely serves).

---

## 5. Platform reality: what iOS does and does not allow

> **This section is a hard constraint set. Every flow in §7 is designed around it.**

- **CON-1 — No programmatic message access.** iOS provides no public API to read the SMS/iMessage database or to observe incoming messages. The app cannot "watch" conversations.
- **CON-2 — No programmatic sending.** iOS provides no public API to send an SMS/iMessage silently. `MFMessageComposeViewController` only opens a prefilled composer the user must send manually. Therefore the product **cannot and will not** auto-reply.
- **CON-3 — App extensions have tight memory budgets.** Keyboard and share extensions run in low-memory jetsam-prone processes (historically tens of MB, far below what a multi-GB model needs). **LLM inference must NOT run inside an extension.** Inference runs in the main app process, which as a foreground app can access multiple GB.
- **CON-4 — Custom keyboard limits.** A custom keyboard can read only the text currently in the active text field (`UITextDocumentProxy`), not the other person's incoming bubbles. With "Full Access" granted it can read a shared App Group container. It is suitable as a **thin client that displays pre-generated suggestions and inserts the chosen one** — not as an inference host.
- **CON-5 — Getting the incoming message in.** Because of CON-1, the incoming text must be supplied by the user via one of: (a) a **screenshot** of the conversation (read by the model's vision capability), (b) the **Share Sheet** (share selected text or a screenshot into the app), or (c) **manual paste/typing**.

**Design consequence:** ReplyLocal is a *human-in-the-loop drafting tool*, not an autoresponder. The strongest UX leans on Gemma 4 E2B's **image understanding** to read a conversation screenshot, plus a companion **keyboard** for one-tap insertion of drafts the main app produced.

---

## 6. The on-device model

### 6.1 Why Gemma 4 E2B

| Property | Gemma 4 E2B | Relevance to this product |
|---|---|---|
| License | **Apache 2.0** | Free commercial use; can bundle/distribute and fine-tune. |
| Effective parameters | **2.3B effective** (5.1B with embeddings) | Runs within a phone's memory budget via Per-Layer Embeddings (PLE). |
| Modalities | **Text, Image, Audio** | Image input enables reading conversation **screenshots**; audio enables future voice-note replies. |
| Context window | **128K tokens** | Ample room for conversation context + style examples + system prompt. |
| Languages | 140+ pre-trained, 35+ out-of-the-box | Supports the second-language and translation use cases. |
| On-device focus | Explicitly optimized for high-end phones | This is the model's intended deployment target. |
| Thinking mode | Configurable | Default **off** for latency; optionally on for harder drafting. |
| Function calling | Native | Future: structured tone/intent control, calendar lookups. |
| System role | Native `system` prompt support | Clean separation of app instructions from user content. |

> **Specs to confirm at build time** (sourced from Google's Gemma 4 model card, last updated 2026-06-10): quantized on-disk size and per-device tokens/sec. Treat the performance numbers in §11 as engineering targets to validate, not guarantees.

### 6.2 Recommended sampling defaults

Per Google's published best practices for Gemma 4: `temperature = 1.0`, `top_p = 0.95`, `top_k = 64`. The app may lower temperature for more conservative/literal drafts (e.g., the "Professional" tone preset).

### 6.3 Runtime options (decide in spike — see §11.2)

| Runtime | Notes |
|---|---|
| **MLX (Apple) — recommended** | Apple-silicon-native; best integration with iPhone GPU/Neural Engine; first-class Gemma support. |
| **llama.cpp** | Mature, portable, strong GGUF quantization ecosystem; good fallback / benchmark baseline. |
| **MediaPipe LLM Inference API** | Google's cross-platform on-device LLM runtime; turnkey Gemma support. |
| **LiteRT-LM** | Google AI Edge runtime for Gemma on edge devices. |

---

## 7. Core user flows

### 7.1 Flow A — Screenshot → drafts (primary)

1. User screenshots the conversation in Messages (or any chat app).
2. User opens ReplyLocal (or shares the screenshot to it via Share Sheet).
3. App runs Gemma 4 E2B **vision** to read the conversation, identifying who-said-what and the latest incoming message.
4. App generates 2–4 reply drafts at the default tone.
5. User taps a draft to copy it (and/or adjusts tone — §7.4), switches to Messages, pastes, reviews, sends.

### 7.2 Flow B — Share Sheet (selected text)

1. In Messages, user long-presses the incoming bubble → **Share** (or Copy) → ReplyLocal share extension.
2. Share extension hands the text to the main app via App Group; main app runs inference.
3. Drafts presented as in Flow A.

### 7.3 Flow C — Keyboard one-tap insert (companion)

1. User has generated drafts in the main app (Flow A/B). Drafts are written to a shared App Group container.
2. In Messages, the user switches to the **ReplyLocal keyboard**, which displays the drafts as tappable chips.
3. Tapping a chip inserts that text into the compose field. User reviews and sends.
   - The keyboard performs **no inference** (CON-3); it only reads pre-generated drafts and inserts the selection.

### 7.4 Tone & adjustment controls (applies to all flows)

- Tone presets: **Warm, Casual, Professional, Concise, Funny, Apologetic, Firm** (configurable set).
- One-tap modifiers: **Shorter, Longer, More formal, Add emoji, Translate to ___**.
- "Regenerate" produces fresh alternatives. All adjustments re-run on-device.

### 7.5 First-run flow

1. Value + privacy explainer ("Everything runs on your phone. Your messages never leave this device.").
2. **Model download** (Wi-Fi recommended; size shown; resumable; user-initiated — see FR-1).
3. Optional: keyboard enablement walkthrough (Settings → Keyboards → add ReplyLocal → enable Full Access, with a plain-language explanation of why).
4. Optional personalization: capture the user's preferred default tone and 1–3 example texts to mirror their style (stored locally).

---

## 8. Functional requirements

### 8.1 Model lifecycle

- **FR-1 — Model download.** The app downloads the Gemma 4 E2B weights on first run, not bundled in the binary. Download is user-initiated, resumable, shows size and progress, and warns on cellular.
  - *Acceptance:* Fresh install prompts download; interrupting and reopening resumes without re-downloading completed chunks; cellular download requires explicit confirmation.
- **FR-2 — Model storage & integrity.** Weights are stored in app storage (excluded from iCloud backup by default), with checksum verification after download.
  - *Acceptance:* Corrupted/partial weights are detected and re-fetched; verified weights load without re-download on subsequent launches.
- **FR-3 — Model removal.** User can delete the model from Settings to reclaim storage; app clearly re-enters the "download required" state.
  - *Acceptance:* Deleting frees the reported storage and disables generation until re-download.

### 8.2 Input capture

- **FR-4 — Screenshot/image input.** The app accepts an image (from share sheet or picker) and uses the model's vision capability to extract conversation context.
  - *Acceptance:* Given a clear conversation screenshot, the app correctly identifies the latest incoming message as the thing to reply to in ≥ 90% of a defined test set.
- **FR-5 — Text input.** The app accepts pasted/typed text and optional prior-turn context.
  - *Acceptance:* Pasted text produces drafts that address that text.
- **FR-6 — Share extension.** A share extension accepts text and images from other apps and routes them to the main app.
  - *Acceptance:* Sharing a Messages screenshot or selected text opens/queues ReplyLocal with that content available to the main app.

### 8.3 Generation

- **FR-7 — Draft generation.** The app generates 2–4 distinct reply drafts for the supplied context and selected tone, fully on-device.
  - *Acceptance:* With network disabled, drafts are produced; a network monitor confirms zero outbound message-content requests (see NFR-2).
- **FR-8 — Tone control.** Selecting a tone preset or modifier regenerates drafts reflecting that tone.
  - *Acceptance:* Human eval shows "Professional" vs "Casual" outputs are reliably distinguishable for the same input.
- **FR-9 — Translation/multilingual.** User can request a draft in a chosen language; the app drafts/translates on-device.
  - *Acceptance:* Output is in the requested language for the supported language set.
- **FR-10 — Regenerate & edit.** User can regenerate alternatives and edit any draft inline before copying.
  - *Acceptance:* Regenerate yields non-identical alternatives; edits are preserved on copy.
- **FR-11 — Streaming output.** Drafts stream token-by-token so the user sees progress.
  - *Acceptance:* First visible token appears within the §11 latency target; UI remains responsive during generation.

### 8.4 Output / hand-off

- **FR-12 — Copy to clipboard.** One tap copies the chosen draft.
  - *Acceptance:* Copied text matches the (possibly edited) draft exactly.
- **FR-13 — Keyboard insertion.** The companion keyboard lists the latest drafts and inserts the tapped one into the active field, performing no inference.
  - *Acceptance:* With Full Access enabled, drafts generated in the app appear in the keyboard and insert correctly into Messages.
- **FR-14 — No auto-send.** The app never sends a message programmatically; hand-off always ends in the user's messaging app under manual control.
  - *Acceptance:* No code path invokes message sending; only copy/insert/prefilled-composer paths exist.

### 8.5 Personalization & safety

- **FR-15 — Style personalization (local).** User can provide example messages; the app conditions drafts on them to mirror the user's voice. Stored only on-device.
  - *Acceptance:* Style examples measurably shift output; deleting them reverts behavior; data never leaves the device.
- **FR-16 — On-device safety filtering.** Generated drafts pass an on-device safety check before display; unsafe content is suppressed/regenerated.
  - *Acceptance:* A red-team prompt set produces no displayed disallowed content above the agreed threshold.
- **FR-17 — Transparent AI labeling.** The UI consistently signals drafts are AI-generated and require human review.
  - *Acceptance:* Every draft surface shows the AI-generated affordance.

---

## 9. UX requirements

- Clean, single-purpose home screen: "Add a message" (screenshot/paste/share) → drafts.
- Drafts shown as cards; tone selector always visible; obvious Copy and Regenerate.
- Persistent, plain-language privacy indicator ("On-device · Offline-capable").
- Full Dynamic Type, VoiceOver, and high-contrast support (see NFR-7).
- Dark mode support.
- No content shown that the user didn't supply (reinforces the privacy model).

---

## 10. Privacy & security requirements

- **NFR-1 — On-device inference.** All message-content inference runs locally. *(Maps to G1.)*
- **NFR-2 — No message-content exfiltration.** No message text/image is sent off-device for inference or logging. Verified by automated network-traffic tests in CI on a fixed scenario set.
- **NFR-3 — Local-only storage.** User content (inputs, drafts, style examples) is stored locally, excluded from cloud backup by default, and deletable in one action.
- **NFR-4 — Minimal, opt-in telemetry.** Any analytics are aggregate, non-content, and opt-in; message text/images are never included. *(See §13.)*
- **NFR-5 — No account required.** The app functions fully without sign-in.
- **NFR-6 — Clipboard hygiene.** The app does not read the clipboard without explicit user action and does not persist clipboard contents beyond the session.

---

## 11. Non-functional requirements (performance, etc.)

### 11.1 Performance targets *(validate during the runtime spike; treat as targets, not guarantees)*

- **NFR-7 — Latency.** On a recent flagship iPhone, time-to-first-token ≤ ~2 s and decode ≥ ~15 tokens/s for a typical reply (≤ ~120 output tokens) at the chosen quantization.
- **NFR-8 — Memory.** Peak main-app memory stays within the foreground budget on supported devices without jetsam termination; inference never runs in an extension (CON-3).
- **NFR-9 — Storage.** Quantized model footprint is disclosed to the user before download and minimized via quantization + PLE caching to fast storage.
- **NFR-10 — Battery/thermal.** A generation session does not cause thermal throttling under normal use; sustained generation is rate-limited if thermal state is elevated.
- **NFR-11 — Offline.** All core flows work with no network after model download.

### 11.2 Engineering spikes required before committing

- **Runtime bake-off:** MLX vs llama.cpp vs MediaPipe LLM Inference on target devices for latency, memory, battery, and vision-input quality.
- **Quantization sweep:** pick the smallest quantization that preserves draft quality on the eval set (§14).
- **Device support matrix:** define minimum supported iPhone by RAM/compute; gate vision/audio features by capability if needed.

---

## 12. Accessibility

- **NFR-12 —** Full VoiceOver labeling on all interactive elements; Dynamic Type to the largest sizes; sufficient contrast; reduced-motion respected. This persona (Alex) is a core beneficiary, so accessibility is a first-class requirement, not an afterthought.

---

## 13. Analytics (privacy-preserving)

- Track only: feature usage counts, draft accept/copy/regenerate rates, latency buckets, crash/error events, model-download success.
- Never track: message inputs, generated text, screenshots, or any content.
- Opt-in on first run; fully functional if declined.

---

## 14. Quality / evaluation

- **Offline eval set:** curated, synthetic conversation contexts (consented/synthetic, never real user data) spanning tones, languages, and screenshot layouts.
- **Metrics:** draft relevance, tone adherence, screenshot-parse accuracy (FR-4), safety pass rate (FR-16), latency/memory on the device matrix.
- **Human review:** periodic blind rating of draft quality vs a baseline.
- **Regression gate:** model/runtime/prompt changes must not drop key metrics below thresholds before shipping.

---

## 15. Risks and mitigations

| ID | Risk | Mitigation |
|---|---|---|
| R1 | Users expect "auto-reply"; iOS forbids it (CON-2). | Set expectations in messaging/onboarding as a *drafting* tool; make copy/insert friction-minimal. |
| R2 | Model too slow/large on older devices. | Define a minimum-device matrix; quantization sweep; graceful "device not supported" state. |
| R3 | Keyboard memory limits (CON-3). | Keep keyboard a thin client; never run the model in the extension. |
| R4 | Screenshot parsing errors (wrong message targeted). | Let user confirm/edit the extracted context before generating; show what was read. |
| R5 | Unsafe or off-tone drafts. | On-device safety filter (FR-16) + human-in-the-loop (FR-14) + AI labeling (FR-17). |
| R6 | Large download deters install. | Lazy, resumable, Wi-Fi-first download; clear value framing before the prompt. |
| R7 | Model license/usage compliance. | Gemma 4 is Apache 2.0; still honor Gemma Prohibited Use Policy and document attribution. |
| R8 | Battery/thermal complaints. | Thermal-aware rate limiting (NFR-10); avoid background inference. |

---

## 16. Roadmap (phased)

### 16.1 MVP (v0.1)
- Text + screenshot input (FR-4, FR-5); on-device generation (FR-7); core tone presets (FR-8); copy to clipboard (FR-12); model download lifecycle (FR-1–FR-3); privacy guarantees (NFR-1–NFR-3); offline (NFR-11). No keyboard yet.

### 16.2 v1.0
- Companion keyboard one-tap insert (FR-13); share extension (FR-6); translation (FR-9); streaming (FR-11); on-device safety filter (FR-16); local style personalization (FR-15); accessibility (NFR-12).

### 16.3 v1.x+ (future)
- Audio/voice-note replies (leverage Gemma 4 E2B audio input); richer function-calling (calendar/contacts lookups, all on-device); iPad/Mac (Catalyst) parity; optional, clearly-labeled opt-in cloud mode for larger models.

---

## 17. Open questions

1. Final minimum-supported device — which iPhone generation/RAM floor?
2. Bundle a quantization tuned for the smallest devices vs. a single mid-tier build?
3. Use ShieldGemma (or equivalent) on-device for FR-16, or a lighter classifier?
4. Monetization (one-time purchase vs. free) given there are no per-inference cloud costs.
5. How much conversation context to feed by default (privacy vs. quality trade-off)?

---

## 18. Appendix A — Gemma 4 E2B reference (verified specs)

Source: Google "Gemma 4 model card," `ai.google.dev/gemma/docs/core/model_card_4` (page last updated 2026-06-10).

| Property | Value |
|---|---|
| Total parameters | 2.3B effective (5.1B with embeddings) |
| Layers | 35 |
| Sliding window | 512 tokens |
| Context length | 128K tokens |
| Vocabulary size | 262K |
| Modalities | Text, Image, Audio |
| Vision encoder | ~150M params |
| Audio encoder | ~300M params |
| License | Apache 2.0 |
| Languages | 140+ pre-trained; 35+ out-of-the-box |
| Recommended sampling | temperature 1.0, top_p 0.95, top_k 64 |
| Audio input max | 30 s |
| On-device runtimes | MLX, llama.cpp, MediaPipe LLM Inference, LiteRT-LM |

## 19. Appendix B — Glossary

- **On-device inference:** running the model's computation locally on the phone, with no server round-trip.
- **PLE (Per-Layer Embeddings):** Gemma 3n/4 technique giving each decoder layer its own token embedding, kept in fast storage, so the *effective* runtime parameter/memory load is far below the total.
- **Effective parameters ("E"):** the reduced active parameter set the model runs with on-device (hence "E2B").
- **App Group:** an iOS shared container letting the main app and its extensions exchange data.
- **Thin client (keyboard):** the keyboard extension only displays/inserts drafts; it never runs the model.
