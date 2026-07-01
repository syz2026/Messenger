import Foundation
import ReplyLocalCore

func runIngestionTests() {
    let fixture: (path: String, directory: URL)
    do {
        fixture = try ChatDBFixture.make()
    } catch {
        T.expect(false, "fixture build failed: \(error)")
        return
    }
    defer { try? FileManager.default.removeItem(at: fixture.directory) }

    let store: ChatDBMessageStore
    do {
        store = try ChatDBMessageStore(path: fixture.path, forceSnapshot: false, snapshotOnFailure: false)
    } catch {
        T.expect(false, "store open failed: \(error)")
        return
    }

    T.group("recentConversations: ordering + decoded previews") {
        let convos = try store.recentConversations(limit: 10)
        T.eq(convos.count, 2)
        // Group chat has the most recent message (date+12).
        T.eq(convos.first?.id, 2)
        T.eq(convos.first?.title, "Weekend Trip")
        T.eq(convos.first?.lastMessagePreview, "I can drive")
        // 1:1 chat; preview decoded from attributedBody; title falls back to handle.
        T.eq(convos.last?.id, 1)
        T.eq(convos.last?.lastMessagePreview, "Perfect, see you then")
        T.eq(convos.last?.title, ChatDBFixture.Handle.alice)
    }

    T.group("messages: chronological, excludes tapbacks, decodes body, attributes sender") {
        let msgs = try store.messages(inChat: 1, limit: 50)
        T.eq(msgs.count, 3)
        T.eq(msgs.map(\.text), ["Hey, are we still on for dinner?", "Yes! 7pm?", "Perfect, see you then"])
        T.eq(msgs.map(\.direction), [.incoming, .outgoing, .incoming])
        T.eq(msgs.first?.senderHandle, ChatDBFixture.Handle.alice)
        T.expect(msgs[1].senderHandle == nil, "outgoing message should have no sender handle")
    }

    T.group("messages: excludes system (item_type) messages") {
        let msgs = try store.messages(inChat: 2, limit: 50)
        T.eq(msgs.map(\.text), ["Who's driving?", "I can drive"])
    }

    T.group("context: latestInbound + chronological turns (FR-6)") {
        guard let ctx = try store.context(forChat: 1, depth: 20) else {
            T.expect(false, "expected context for chat 1")
            return
        }
        T.eq(ctx.turns.count, 3)
        T.eq(ctx.latestInbound?.text, "Perfect, see you then")
        T.eq(ctx.conversation.participants.map(\.handle), [ChatDBFixture.Handle.alice])
    }

    T.group("conversation: group participants + isGroup") {
        let convo = try store.conversation(id: 2)
        T.eq(convo?.participants.count, 2)
        T.expect(convo?.isGroup == true, "chat 2 should be a group")
        T.expect(convo?.participants.map(\.handle).contains(ChatDBFixture.Handle.bob) == true)
    }

    T.group("AppleDate round-trips nanoseconds") {
        let d = Date(timeIntervalSinceReferenceDate: 700_000_123)
        let raw = AppleDate.rawNanoseconds(from: d)
        let back = AppleDate.date(fromRaw: raw)
        T.expect(abs(back.timeIntervalSinceReferenceDate - d.timeIntervalSinceReferenceDate) < 0.001)
    }
}
