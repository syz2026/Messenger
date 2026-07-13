import Foundation
import ReplyLocalCore
import ReplyLocalInference

// Verifies real on-device Gemma inference end-to-end (download + load + generate)
// outside the GUI. Usage: MLXSmoke [tier] [--drafts N] (defaults: compact, 1).
let args = Array(CommandLine.arguments.dropFirst())
let usage = "Usage: MLXSmoke [tier] [--drafts N]"

let tier: ModelTier
var draftCount = 1
var index = 0

if let first = args.first, !first.hasPrefix("--") {
    tier = ModelTier(rawValue: first) ?? .compact
    index = 1
} else {
    tier = .compact
}

while index < args.count {
    let flag = args[index]
    guard flag == "--drafts" else {
        print("[MLXSmoke] ERROR: unexpected argument '\(flag)'")
        print("[MLXSmoke] \(usage)")
        Diagnostics._flushForTesting()
        exit(2)
    }
    guard index + 1 < args.count, let parsed = Int(args[index + 1]) else {
        print("[MLXSmoke] ERROR: --drafts requires an integer")
        print("[MLXSmoke] \(usage)")
        Diagnostics._flushForTesting()
        exit(2)
    }
    draftCount = min(max(parsed, 1), 4)
    index += 2
}

let sampling: SamplingParameters = draftCount > 1 ? .gemmaMultiDraft : .gemmaDefault

let context = ManualContext.fromPasted("Are we still on for dinner tonight? 7pm?")
let request = DraftRequest(context: context, tone: .warm, count: draftCount, sampling: sampling)
let generator = MLXReplyGenerator(tier: tier)

print("[MLXSmoke] tier=\(tier.modelName) drafts=\(draftCount) — loading model (first run downloads weights)…")
let start = Date()
do {
    let drafts = try await generator.generateDrafts(request)
    let elapsed = String(format: "%.1f", Date().timeIntervalSince(start))
    for (draftIndex, draft) in drafts.enumerated() {
        print("[MLXSmoke] DRAFT \(draftIndex + 1) (\(draft.tone.rawValue)): \(draft.text)")
    }
    print("[MLXSmoke] OK — \(drafts.count) draft(s) in \(elapsed)s")
} catch {
    print("[MLXSmoke] ERROR: \(error)")
    Diagnostics._flushForTesting()
    exit(1)
}

Diagnostics._flushForTesting()
