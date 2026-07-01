import Foundation
import ReplyLocalCore
import ReplyLocalInference

// Verifies real on-device Gemma inference end-to-end (download + load + generate)
// outside the GUI. Usage: MLXSmoke [tier] [count]  (defaults: compact, 3 — to
// mirror the GUI app, which generates 3 drafts).
let args = Array(CommandLine.arguments.dropFirst())
let tier = ModelTier(rawValue: args.first ?? "compact") ?? .compact
let count = args.count > 1 ? (Int(args[1]) ?? 3) : 3

let context = ManualContext.fromPasted("Are we still on for dinner tonight? 7pm?")
let request = DraftRequest(context: context, tone: .warm, count: count)
let generator = MLXReplyGenerator(tier: tier)

print("[MLXSmoke] tier=\(tier.modelName) — loading model (first run downloads weights)…")
let start = Date()
do {
    let drafts = try await generator.generateDrafts(request)
    let elapsed = String(format: "%.1f", Date().timeIntervalSince(start))
    for draft in drafts {
        print("[MLXSmoke] DRAFT (\(draft.tone.rawValue)): \(draft.text)")
    }
    print("[MLXSmoke] OK — \(drafts.count) draft(s) in \(elapsed)s")
} catch {
    print("[MLXSmoke] ERROR: \(error)")
    exit(1)
}
