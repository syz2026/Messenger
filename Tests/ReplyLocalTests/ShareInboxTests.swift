import Foundation
import ReplyLocalSharedHandoff

func runShareInboxTests() {
    T.group("share inbox: mismatch preserves newer tokened payload") {
        let defaults = makeIsolatedShareInboxDefaults()
        ShareInbox.write("new payload", token: "new-token", defaults: defaults)

        let mismatched = ShareInbox.consume(expectedToken: "old-token", defaults: defaults)
        T.eq(mismatched, nil)

        let stillThere = ShareInbox.consume(expectedToken: "new-token", defaults: defaults)
        T.eq(stillThere, "new payload")
    }

    T.group("share inbox: matching token consumes and clears atomically") {
        let defaults = makeIsolatedShareInboxDefaults()
        ShareInbox.write("payload", token: "tok-1", defaults: defaults)

        let first = ShareInbox.consume(expectedToken: "tok-1", defaults: defaults)
        T.eq(first, "payload")

        let second = ShareInbox.consume(expectedToken: "tok-1", defaults: defaults)
        T.eq(second, nil)
    }

    T.group("share inbox: malformed tokened payload clears safely") {
        let defaults = makeIsolatedShareInboxDefaults()
        defaults.set("payload", forKey: "inbox.sharedText")
        defaults.removeObject(forKey: "inbox.sharedToken")

        let consumed = ShareInbox.consume(expectedToken: "tok-1", defaults: defaults)
        T.eq(consumed, nil)
        T.eq(defaults.string(forKey: "inbox.sharedText"), nil)
        T.eq(defaults.string(forKey: "inbox.sharedToken"), nil)
    }
}

private func makeIsolatedShareInboxDefaults() -> UserDefaults {
    let suite = "ReplyLocalTests.ShareInbox.\(UUID().uuidString)"
    guard let defaults = UserDefaults(suiteName: suite) else {
        fatalError("failed to create isolated UserDefaults suite")
    }
    defaults.removePersistentDomain(forName: suite)
    return defaults
}
