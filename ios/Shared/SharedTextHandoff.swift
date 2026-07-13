import Foundation

public enum SharedTextHandoff {
    public static let maxInlineCharacters = 2000
    public static let pasteboardTokenType = "com.replylocal.handoff.clipboard-token"

    public enum Intent: Equatable {
        case inlineText(String)
        case clipboardPayload(token: String)
        case inboxOrDefault
    }

    public static func appURL(for text: String, clipboardToken: String? = nil) -> URL? {
        var components = URLComponents()
        components.scheme = "replylocal"
        components.host = "draft"
        if text.count <= maxInlineCharacters {
            components.queryItems = [URLQueryItem(name: "text", value: text)]
        } else {
            guard let clipboardToken, !clipboardToken.isEmpty else { return nil }
            components.queryItems = [URLQueryItem(name: "clipboard", value: clipboardToken)]
        }
        return components.url
    }

    public static func intent(from url: URL) -> Intent {
        guard isDraftURL(url),
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return .inboxOrDefault
        }
        let queryItems = components.queryItems ?? []
        let textItems = queryItems.filter { $0.name == "text" }
        let clipboardItems = queryItems.filter { $0.name == "clipboard" }

        if textItems.count == 1,
           clipboardItems.isEmpty,
           let text = textItems[0].value,
           !text.isEmpty {
            return .inlineText(text)
        }

        if clipboardItems.count == 1,
           textItems.isEmpty,
           let token = clipboardItems[0].value,
           !token.isEmpty {
            return .clipboardPayload(token: token)
        }

        return .inboxOrDefault
    }

    private static func isDraftURL(_ url: URL) -> Bool {
        guard url.scheme?.caseInsensitiveCompare("replylocal") == .orderedSame else {
            return false
        }
        let hostMatch = url.host?.caseInsensitiveCompare("draft") == .orderedSame
        let pathMatch = url.path.caseInsensitiveCompare("/draft") == .orderedSame
        return hostMatch || pathMatch
    }
}
