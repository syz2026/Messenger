import Foundation
import ReplyLocalCore

func runPermissionsTests() {
    T.group("FDA probe: readable file → granted") {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("repl-\(UUID().uuidString).db")
        try "x".write(to: tmp, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let mgr = PermissionsManager(chatDBPath: tmp.path)
        T.eq(mgr.fullDiskAccessStatus(), .granted)
    }

    T.group("FDA probe: missing file → unknown") {
        let mgr = PermissionsManager(chatDBPath: "/nonexistent/\(UUID().uuidString)/chat.db")
        T.eq(mgr.fullDiskAccessStatus(), .unknown)
    }

    T.group("permission metadata is complete") {
        T.eq(Permission.allCases.count, 2)
        for p in Permission.allCases {
            T.expect(!p.title.isEmpty, "title for \(p)")
            T.expect(!p.rationale.isEmpty, "rationale for \(p)")
            T.expect(!p.degradedBehavior.isEmpty, "degraded behavior for \(p)")
            T.expect(p.settingsURLString.hasPrefix("x-apple.systempreferences:"), "settings URL for \(p)")
        }
    }

    T.group("manual context fallback (FR-7)") {
        let ctx = ManualContext.fromPasted("Can you send the deck?", senderName: "Dana")
        T.eq(ctx.latestInbound?.text, "Can you send the deck?")
        T.eq(ctx.conversation.title, "Dana")
        T.expect(ManualContext.isManual(ctx.conversation), "manual conversation should be flagged")
    }
}
