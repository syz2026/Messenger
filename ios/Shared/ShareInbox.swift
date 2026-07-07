import Foundation

/// Opportunistic hand-off between the share extension and the main app. The
/// PRIMARY carrier is the replylocal://draft?text= URL (entitlement-free, works
/// on free-team signing); this inbox only bridges cross-process when an App
/// Group happens to be provisioned, and always works same-process (test hook).
/// Compiled into both targets (no framework needed for two functions).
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
