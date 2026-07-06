import Foundation

/// App Group hand-off between the share extension and the main app: the extension
/// drops shared text in, the app consumes it on next foreground. Compiled into
/// both targets (no framework needed for two functions).
enum ShareInbox {
    static let appGroupID = "group.com.replylocal.ios"
    private static let key = "inbox.sharedText"

    static func write(_ text: String) {
        let defaults = UserDefaults(suiteName: appGroupID)
        defaults?.set(text, forKey: key)
    }

    /// Returns and clears the pending shared text, if any.
    static func consume() -> String? {
        let defaults = UserDefaults(suiteName: appGroupID)
        guard let text = defaults?.string(forKey: key), !text.isEmpty else { return nil }
        defaults?.removeObject(forKey: key)
        return text
    }
}
