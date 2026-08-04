import Foundation
import ReplyLocalCore

func runHandoffTests() {
    let guardian = RecipientGuard()

    let alice = Conversation(id: 1, guid: "g", chatIdentifier: "+15551234567", displayName: "",
                             participants: [Participant(handle: "+15551234567", displayName: "Alice Adams")])
    let group = Conversation(id: 2, guid: "g2", chatIdentifier: "chat", displayName: "Weekend Trip",
                             participants: [Participant(handle: "+1"), Participant(handle: "+2")])

    T.group("recipient guard: matches by display name") {
        T.eq(guardian.evaluate(conversation: alice, frontmostTitle: "Alice Adams"), .match)
    }

    T.group("recipient guard: matches by phone digits despite formatting") {
        T.eq(guardian.evaluate(conversation: alice, frontmostTitle: "(555) 123-4567"), .match)
    }

    T.group("recipient guard: matches group by name") {
        T.eq(guardian.evaluate(conversation: group, frontmostTitle: "Weekend Trip"), .match)
    }

    T.group("recipient guard: blocks on mismatch (FR-15)") {
        let result = guardian.evaluate(conversation: alice, frontmostTitle: "Bob Brown")
        T.eq(result, .mismatch(found: "Bob Brown"))
    }

    T.group("recipient guard: short-substring false positive is blocked (FR-15)") {
        // "Jo" must NOT match frontmost "Jordan Smith" (would have matched before the fix).
        let jo = Conversation(id: 9, guid: "g", chatIdentifier: "jo@example.com",
                              participants: [Participant(handle: "jo@example.com", displayName: "Jo")])
        T.eq(guardian.evaluate(conversation: jo, frontmostTitle: "Jordan Smith"), .mismatch(found: "Jordan Smith"))
    }

    T.group("recipient guard: single shared digit does not match (FR-15)") {
        // A short numeric title must not match a real phone number on one shared digit.
        T.eq(guardian.evaluate(conversation: alice, frontmostTitle: "Room 5"), .mismatch(found: "Room 5"))
    }

    T.group("recipient guard: indeterminate when title unknown") {
        T.eq(guardian.evaluate(conversation: alice, frontmostTitle: nil), .indeterminate)
        T.eq(guardian.evaluate(conversation: alice, frontmostTitle: "   "), .indeterminate)
    }

    T.group("recipient guard: manual conversation is indeterminate") {
        let manual = ManualContext.fromPasted("hi", senderName: "Them").conversation
        T.eq(guardian.evaluate(conversation: manual, frontmostTitle: "Anything"), .indeterminate)
    }

    T.group("handoff result: accessibilityPermissionRequired requires permission") {
        T.eq(HandoffResult.accessibilityPermissionRequired.requiresAccessibilityPermission, true)
    }

    T.group("handoff result: requiresAccessibilityPermission is false for other cases") {
        T.eq(HandoffResult.inserted.requiresAccessibilityPermission, false)
        T.eq(HandoffResult.copiedToClipboard.requiresAccessibilityPermission, false)
        T.eq(
            HandoffResult.blockedRecipientMismatch(expected: "Alice", found: "Bob").requiresAccessibilityPermission,
            false
        )
        T.eq(HandoffResult.failed("Messages isn’t running.").requiresAccessibilityPermission, false)
    }
}
