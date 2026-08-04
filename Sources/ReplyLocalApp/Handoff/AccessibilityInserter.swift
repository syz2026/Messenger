import AppKit
import ApplicationServices
import CoreGraphics
import ReplyLocalCore

/// Places a draft into the Messages compose field (FR-13), after running the
/// recipient safety guard (FR-15). It copies the draft to the clipboard and
/// synthesizes a Cmd-V paste — far more reliable than setting the field's `AXValue`
/// directly, which the Messages compose field frequently ignores. Falls back to
/// leaving the draft on the clipboard if Accessibility is unavailable or Messages
/// isn't running (PERM-3).
///
/// Never sends the message (FR-16) — it only fills the compose field.
struct AccessibilityInserter: DraftHandoff {
    private let guardian = RecipientGuard()
    private let permissions = PermissionsManager()
    private let fallback = ClipboardInserter()

    func insert(_ text: String, for conversation: Conversation) async -> HandoffResult {
        guard permissions.accessibilityStatus() == .granted else {
            Diagnostics.log("insert: accessibility not granted -> clipboard")
            _ = await fallback.insert(text, for: conversation)
            return .accessibilityPermissionRequired
        }

        let pid: pid_t? = await MainActor.run {
            guard let app = MessagesApp.runningApplication() else { return nil }
            app.activate()
            return app.processIdentifier
        }
        guard let pid else {
            Diagnostics.log("insert: Messages not running")
            return .failed("Messages isn’t running.")
        }

        // Give the window server a moment to bring Messages forward.
        try? await Task.sleep(nanoseconds: 250_000_000)

        let title: String? = await MainActor.run {
            AX.focusedWindowTitle(AXUIElementCreateApplication(pid))
        }

        switch guardian.evaluate(conversation: conversation, frontmostTitle: title) {
        case .mismatch(let found):
            Diagnostics.log("insert: blocked, recipient mismatch (found “\(found)”)")
            return .blockedRecipientMismatch(expected: conversation.title, found: found)
        case .match, .indeterminate:
            break
        }

        // Put the draft on the clipboard and focus the compose field.
        let previousClipboard: String? = await MainActor.run {
            let pasteboard = NSPasteboard.general
            let previous = pasteboard.string(forType: .string)
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
            AX.focusComposeField(AXUIElementCreateApplication(pid))
            return previous
        }

        // Let the focus change settle, then synthesize Cmd-V to paste into Messages.
        try? await Task.sleep(nanoseconds: 60_000_000)
        Diagnostics.log("insert: paste start")
        let pasted = await MainActor.run { AX.synthesizePaste() }
        guard pasted else {
            // The draft is already on the clipboard, so the user can paste manually.
            Diagnostics.log("insert: synthesize paste failed -> clipboard")
            return .copiedToClipboard
        }

        // Restore the user's previous clipboard shortly after the paste lands, so
        // Insert doesn't clobber it. Scheduled so it doesn't delay the result.
        if let previousClipboard {
            await MainActor.run {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                    let pasteboard = NSPasteboard.general
                    pasteboard.clearContents()
                    pasteboard.setString(previousClipboard, forType: .string)
                }
            }
        }
        Diagnostics.log("insert: paste done -> inserted")
        return .inserted
    }
}

/// Thin wrappers over the AX / CoreGraphics APIs. The `kAX...` constants are
/// referenced as string literals to avoid touching imported global vars (Swift 6
/// concurrency).
enum AX {
    static func focusedWindowTitle(_ axApp: AXUIElement) -> String? {
        let window = copyElement(axApp, "AXFocusedWindow") ?? copyElement(axApp, "AXMainWindow")
        guard let window else { return nil }
        return copyAttribute(window, "AXTitle") as? String
    }

    /// Best-effort: focus the Messages compose field so a synthesized paste lands in
    /// it. No-op if it can't be located (Messages usually focuses it when its window
    /// is frontmost anyway).
    @discardableResult
    static func focusComposeField(_ axApp: AXUIElement) -> Bool {
        if let focused = copyElement(axApp, "AXFocusedUIElement"), isTextInput(focused) {
            return true
        }
        guard let window = copyElement(axApp, "AXFocusedWindow") ?? copyElement(axApp, "AXMainWindow"),
              let field = findComposeField(window, depth: 0) else {
            return false
        }
        return AXUIElementSetAttributeValue(field, "AXFocused" as CFString, kCFBooleanTrue) == .success
    }

    /// Synthesizes a Cmd-V keystroke (the reliable way to fill the Messages compose
    /// field). Requires Accessibility, which the caller verifies. Returns whether the
    /// key events were created and posted.
    static func synthesizePaste() -> Bool {
        let source = CGEventSource(stateID: .combinedSessionState)
        let vKeyCode: CGKeyCode = 9   // kVK_ANSI_V
        guard let keyDown = CGEvent(keyboardEventSource: source, virtualKey: vKeyCode, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: vKeyCode, keyDown: false) else {
            return false
        }
        keyDown.flags = .maskCommand
        keyUp.flags = .maskCommand
        keyDown.post(tap: .cghidEventTap)
        keyUp.post(tap: .cghidEventTap)
        return true
    }

    // MARK: - Low-level helpers

    private static func isTextInput(_ element: AXUIElement) -> Bool {
        let role = copyAttribute(element, "AXRole") as? String
        return role == "AXTextArea" || role == "AXTextField"
    }

    private static func copyAttribute(_ element: AXUIElement, _ attribute: String) -> AnyObject? {
        var value: AnyObject?
        let result = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        return result == .success ? value : nil
    }

    private static func copyElement(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
        guard let value = copyAttribute(element, attribute) else { return nil }
        guard CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    private static func findComposeField(_ element: AXUIElement, depth: Int) -> AXUIElement? {
        if depth > 14 { return nil }
        if isTextInput(element) { return element }
        guard let children = copyAttribute(element, "AXChildren") as? [AXUIElement] else { return nil }
        for child in children {
            if let found = findComposeField(child, depth: depth + 1) { return found }
        }
        return nil
    }
}
