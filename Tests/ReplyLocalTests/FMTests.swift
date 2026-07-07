import Foundation
import ReplyLocalCore
#if canImport(FoundationModels)
import ReplyLocalFM
#endif

/// Tests for the Foundation Models generator (the iOS engine). The framework is
/// shared with macOS 26, so the exact code path the iPhone runs is exercised
/// here: pure helpers always; a live one-draft generation when Apple
/// Intelligence is available on this machine.
func runFMTests() {
    #if canImport(FoundationModels)
    guard #available(macOS 26.0, *) else {
        print("· fm: skipped (needs macOS 26)")
        return
    }

    T.group("fm: temperature jitter is clamped, deterministic, and total") {
        for variant in [-3, -1, 0, 1, 2, 3, 7] {
            for nonce in [Int.min, -5, 0, 5, Int.max] {
                let t = FoundationModelReplyGenerator.temperature(variant: variant, nonce: nonce)
                T.expect((0.1...1.3).contains(t), "temperature \(t) out of range for v=\(variant) n=\(nonce)")
            }
        }
        T.eq(FoundationModelReplyGenerator.temperature(variant: 0, nonce: 0), 0.9)
        T.expect(
            FoundationModelReplyGenerator.temperature(variant: 0, nonce: 0)
                != FoundationModelReplyGenerator.temperature(variant: 1, nonce: 0),
            "variants should sample differently")
    }

    T.group("fm: variant prompt adds a variation hint only for alternatives") {
        let base = "Write a reply."
        T.eq(FoundationModelReplyGenerator.variantPrompt(base, variant: 0, nonce: 0), base)
        let v1 = FoundationModelReplyGenerator.variantPrompt(base, variant: 1, nonce: 0)
        T.expect(v1.hasPrefix(base) && v1.contains("variation 2"), "variant 1 should carry a hint")
        let regen = FoundationModelReplyGenerator.variantPrompt(base, variant: 0, nonce: 3)
        T.expect(regen != base, "regeneration should vary the prompt")
    }

    T.group("fm: cleaned() strips wrapping quotes, whitespace, and attribution prefixes") {
        T.eq(FoundationModelReplyGenerator.cleaned("\"Sounds good!\""), "Sounds good!")
        T.eq(FoundationModelReplyGenerator.cleaned("  Sounds good!\n"), "Sounds good!")
        T.eq(FoundationModelReplyGenerator.cleaned("\"\""), "")
        T.eq(FoundationModelReplyGenerator.cleaned("say \"hi\" to her"), "say \"hi\" to her",
             "inner quotes must survive")
        T.eq(FoundationModelReplyGenerator.cleaned("Me: Yes! See you then."), "Yes! See you then.",
             "transcript attribution prefix must be stripped (seen in live sim run)")
        T.eq(FoundationModelReplyGenerator.cleaned("\"Me: Yes!\""), "Yes!")
        T.eq(FoundationModelReplyGenerator.cleaned("Mexico is great"), "Mexico is great",
             "words starting with Me must survive")
    }

    T.group("fm: availability reports a state (and a reason when unavailable)") {
        switch FoundationModelReplyGenerator.availability() {
        case .available:
            print("  · Apple Intelligence AVAILABLE on this machine")
            T.expect(true)
        case .unavailable(let reason):
            print("  · unavailable: \(reason)")
            T.expect(!reason.isEmpty, "unavailability must carry a user-facing reason")
        }
    }

    if case .available = FoundationModelReplyGenerator.availability() {
        T.group("fm: LIVE regenerate (nonce=1, two sequential sessions)") {
            let generator = FoundationModelReplyGenerator()
            let request = DraftRequest(
                context: ManualContext.fromPasted("Can you send me the report by Friday?"),
                tone: .professional,
                count: 2,
                regenerationNonce: 1   // exercises variantPrompt + temperature jitter live (H-C)
            )
            let box = ResultBox()
            let semaphore = DispatchSemaphore(value: 0)
            Task {
                do { box.value = .success(try await generator.generateDrafts(request)) }
                catch { box.value = .failure(error) }
                semaphore.signal()
            }
            switch semaphore.wait(timeout: .now() + 120) {
            case .timedOut:
                T.expect(false, "FM regenerate timed out after 120s")
            case .success:
                switch box.value {
                case .success(let drafts):
                    T.eq(drafts.count, 2)
                    T.expect(drafts.allSatisfy { !$0.text.isEmpty }, "regenerated drafts should not be empty")
                    print("  · regen draft 0: \((drafts.first?.text ?? "").prefix(60))")
                case .failure(let error):
                    T.expect(false, "FM regenerate failed (rate limit? H-D): \(error.localizedDescription)")
                case nil:
                    T.expect(false, "no result recorded")
                }
            }
        }

        T.group("fm: LIVE one-draft generation on the system model") {
            let generator = FoundationModelReplyGenerator()
            let request = DraftRequest(
                context: ManualContext.fromPasted("Are we still on for dinner tonight at 7?"),
                tone: .casual,
                count: 1
            )
            let box = ResultBox()
            let semaphore = DispatchSemaphore(value: 0)
            Task {
                do { box.value = .success(try await generator.generateDrafts(request)) }
                catch { box.value = .failure(error) }
                semaphore.signal()
            }
            switch semaphore.wait(timeout: .now() + 90) {
            case .timedOut:
                T.expect(false, "FM generation timed out after 90s")
            case .success:
                switch box.value {
                case .success(let drafts):
                    T.eq(drafts.count, 1)
                    let text = drafts.first?.text ?? ""
                    T.expect(!text.isEmpty, "draft should not be empty")
                    print("  · FM draft: \(text.prefix(80))")
                case .failure(let error):
                    T.expect(false, "FM generation failed: \(error.localizedDescription)")
                case nil:
                    T.expect(false, "no result recorded")
                }
            }
        }
    } else {
        print("· fm: live generation skipped (Apple Intelligence unavailable here)")
    }
    #else
    print("· fm: skipped (FoundationModels not in this toolchain's SDK)")
    #endif
}

private final class ResultBox: @unchecked Sendable {
    var value: Result<[Draft], Error>?
}
