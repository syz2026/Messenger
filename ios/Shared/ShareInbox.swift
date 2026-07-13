import Foundation

/// Opportunistic hand-off between the share extension and the main app. The
/// token-bound pasteboard item is the reliable no-entitlement carrier for long
/// payloads. This inbox is opportunistic cross-process storage (when an App
/// Group is provisioned) and same-process test support.
public enum ShareInbox {
    public static let appGroupID = "group.com.replylocal.ios"
    private static let textKey = "inbox.sharedText"
    private static let tokenKey = "inbox.sharedToken"

    public static func write(_ text: String, defaults: UserDefaults? = nil) {
        write(text, token: nil, defaults: defaults)
    }

    public static func write(_ text: String, token: String?, defaults: UserDefaults? = nil) {
        let defaults = defaults ?? UserDefaults(suiteName: appGroupID)
        defaults?.set(text, forKey: textKey)
        if let token, !token.isEmpty {
            defaults?.set(token, forKey: tokenKey)
        } else {
            defaults?.removeObject(forKey: tokenKey)
        }
    }

    /// Returns and clears the pending shared text, if any.
    public static func consume(defaults: UserDefaults? = nil) -> String? {
        let defaults = defaults ?? UserDefaults(suiteName: appGroupID)
        guard let text = defaults?.string(forKey: textKey), !text.isEmpty else {
            clear(defaults)
            return nil
        }
        clear(defaults)
        return text
    }

    /// Returns and clears a pending payload only when its token matches.
    /// Preserves mismatched valid payloads (likely newer shares), and clears
    /// malformed tokened payloads (missing text/token) to avoid stale corruption.
    public static func consume(expectedToken: String, defaults: UserDefaults? = nil) -> String? {
        guard !expectedToken.isEmpty else { return nil }
        let defaults = defaults ?? UserDefaults(suiteName: appGroupID)
        guard let text = defaults?.string(forKey: textKey),
              !text.isEmpty,
              let token = defaults?.string(forKey: tokenKey),
              !token.isEmpty else {
            clear(defaults)
            return nil
        }
        guard token == expectedToken else {
            return nil
        }
        clear(defaults)
        return text
    }

    private static func clear(_ defaults: UserDefaults?) {
        defaults?.removeObject(forKey: textKey)
        defaults?.removeObject(forKey: tokenKey)
    }
}
