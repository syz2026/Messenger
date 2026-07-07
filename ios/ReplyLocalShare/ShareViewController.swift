import UIKit
import UniformTypeIdentifiers

/// Share-sheet entry point: grabs the shared plain text, drops it in the App
/// Group inbox for the main app, best-effort opens the app, and dismisses.
/// Does zero inference — stays far below extension memory limits.
final class ShareViewController: UIViewController {
    private let statusLabel = UILabel()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground

        statusLabel.text = "Sending to ReplyLocal…"
        statusLabel.font = .preferredFont(forTextStyle: .headline)
        statusLabel.textAlignment = .center
        statusLabel.numberOfLines = 0
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(statusLabel)
        NSLayoutConstraint.activate([
            statusLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            statusLabel.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            statusLabel.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 24),
            statusLabel.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -24),
        ])
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        extractSharedText { [weak self] text in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let text, !text.isEmpty {
                    // Primary hand-off: the payload travels INSIDE the URL, so no
                    // App Group entitlement is needed (free-team signable). The
                    // inbox write is opportunistic (works if a group is provisioned);
                    // the clipboard is the last-resort carrier if the app can't be
                    // opened from the share sheet.
                    ShareInbox.write(text)
                    UIPasteboard.general.string = text
                    let opened = self.openMainApp(with: text)
                    self.statusLabel.text = opened
                        ? "Drafting in ReplyLocal…"
                        : "Copied. Open ReplyLocal and tap Paste to draft a reply."
                    self.finish(after: opened ? 0.4 : 1.4)
                } else {
                    self.statusLabel.text = "No text found to share."
                    self.finish(after: 1.0)
                }
            }
        }
    }

    private func finish(after seconds: Double) {
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            self?.extensionContext?.completeRequest(returningItems: nil)
        }
    }

    /// First plain-text (or URL, as a fallback) attachment in the share payload.
    private func extractSharedText(completion: @escaping @Sendable (String?) -> Void) {
        let attachments = (extensionContext?.inputItems as? [NSExtensionItem])?
            .compactMap(\.attachments)
            .flatMap { $0 } ?? []

        if let provider = attachments.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) }) {
            provider.loadItem(forTypeIdentifier: UTType.plainText.identifier) { item, _ in
                completion(item as? String ?? (item as? Data).flatMap { String(data: $0, encoding: .utf8) })
            }
            return
        }
        if let provider = attachments.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.url.identifier) }) {
            provider.loadItem(forTypeIdentifier: UTType.url.identifier) { item, _ in
                completion((item as? URL)?.absoluteString)
            }
            return
        }
        completion(nil)
    }

    /// Extensions can't call UIApplication.shared; walk the responder chain and
    /// invoke open(_:) selector-wise. Blocked in some contexts — the clipboard
    /// (and, when provisioned, the App Group inbox) carries the payload then.
    /// The text rides inline in the URL so the hand-off needs no entitlements.
    @discardableResult
    private func openMainApp(with text: String) -> Bool {
        let capped = String(text.prefix(2000))   // keep the URL a sane size
        let encoded = capped.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        guard let url = URL(string: "replylocal://draft?text=\(encoded)") else { return false }
        var responder: UIResponder? = self
        while let current = responder {
            if let application = current as? UIApplication {
                application.open(url, options: [:], completionHandler: nil)
                return true
            }
            responder = current.next
        }
        return false
    }
}
