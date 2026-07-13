import Foundation
import ReplyLocalSharedHandoff

func runSharedTextHandoffTests() {
    T.group("shared handoff: exact limit keeps inline text") {
        let text = String(repeating: "a", count: SharedTextHandoff.maxInlineCharacters)
        let url = SharedTextHandoff.appURL(for: text)
        T.notNil(url, "expected handoff URL")
        guard let url else { return }
        T.eq(SharedTextHandoff.intent(from: url), .inlineText(text), "should round-trip inline")
    }

    T.group("shared handoff: over limit switches to tokenized clipboard intent") {
        let text = String(repeating: "b", count: SharedTextHandoff.maxInlineCharacters + 1)
        let token = UUID().uuidString
        let url = SharedTextHandoff.appURL(for: text, clipboardToken: token)
        T.notNil(url, "expected handoff URL")
        guard let url else { return }
        T.eq(SharedTextHandoff.intent(from: url), .clipboardPayload(token: token))

        let queryItems = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let hasTextItem = queryItems.contains(where: { $0.name == "text" })
        T.expect(!hasTextItem, "clipboard URL must not carry text")
    }

    T.group("shared handoff: unicode text survives inline round trip") {
        let text = "Hi 👋 你好 مرحبا cafe\u{301}"
        let url = SharedTextHandoff.appURL(for: text)
        T.notNil(url, "expected handoff URL")
        guard let url else { return }
        T.eq(SharedTextHandoff.intent(from: url), .inlineText(text))
    }

    T.group("shared handoff: bare draft URL means inbox/default") {
        let url = URL(string: "replylocal://draft")!
        T.eq(SharedTextHandoff.intent(from: url), .inboxOrDefault)
    }

    T.group("shared handoff: empty clipboard token is rejected for over-limit text") {
        let text = String(repeating: "c", count: SharedTextHandoff.maxInlineCharacters + 1)
        let url = SharedTextHandoff.appURL(for: text, clipboardToken: "")
        T.eq(url, nil)
    }

    T.group("shared handoff: duplicate text query items fail closed") {
        let url = URL(string: "replylocal://draft?text=one&text=two")!
        T.eq(SharedTextHandoff.intent(from: url), .inboxOrDefault)
    }

    T.group("shared handoff: duplicate clipboard query items fail closed") {
        let url = URL(string: "replylocal://draft?clipboard=tok1&clipboard=tok2")!
        T.eq(SharedTextHandoff.intent(from: url), .inboxOrDefault)
    }

    T.group("shared handoff: conflicting text and clipboard query fails closed") {
        let url = URL(string: "replylocal://draft?text=hello&clipboard=tok")!
        T.eq(SharedTextHandoff.intent(from: url), .inboxOrDefault)
    }

    T.group("shared handoff: empty clipboard token parses as inbox/default") {
        let url = URL(string: "replylocal://draft?clipboard=")!
        T.eq(SharedTextHandoff.intent(from: url), .inboxOrDefault)
    }

    T.group("shared handoff: malformed scheme fails closed") {
        let url = URL(string: "https://draft?text=hello")!
        T.eq(SharedTextHandoff.intent(from: url), .inboxOrDefault)
    }

    T.group("shared handoff: malformed host fails closed") {
        let url = URL(string: "replylocal://other?text=hello")!
        T.eq(SharedTextHandoff.intent(from: url), .inboxOrDefault)
    }
}
