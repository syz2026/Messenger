import UIKit
import UniformTypeIdentifiers

/// Share-sheet entry point: short text uses an inline draft URL; long text uses
/// token-bound pasteboard transport with opportunistic inbox backup. The
/// extension does zero inference, staying well below memory limits.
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
                    // Entitlement-free hand-off: short text rides inline in the URL.
                    // Longer text uses token-bound clipboard/inbox transport and the
                    // URL carries only that tokenized clipboard intent.
                    let clipboardToken = text.count > SharedTextHandoff.maxInlineCharacters
                        ? UUID().uuidString
                        : nil

                    ShareInbox.write(text, token: clipboardToken)

                    var pasteboardItem: [String: Any] = [UTType.plainText.identifier: text]
                    if let clipboardToken {
                        pasteboardItem[SharedTextHandoff.pasteboardTokenType] = clipboardToken
                    }
                    UIPasteboard.general.setItems([pasteboardItem], options: [:])

                    self.openMainApp(with: text, clipboardToken: clipboardToken) { [weak self] opened in
                        guard let self else { return }
                        self.statusLabel.text = opened
                            ? "Drafting in ReplyLocal…"
                            : "Copied. Open ReplyLocal and tap Paste to draft a reply."
                        self.finish(after: opened ? 0.4 : 1.4)
                    }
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
    /// The helper decides URL shape: inline text for small payloads, tokenized
    /// clipboard intent for larger payloads (never truncating long content).
    private func openMainApp(with text: String,
                             clipboardToken: String?,
                             completion: @escaping @MainActor (Bool) -> Void) {
        guard let url = SharedTextHandoff.appURL(for: text, clipboardToken: clipboardToken) else {
            completion(false)
            return
        }
        var responder: UIResponder? = self
        while let current = responder {
            if let application = current as? UIApplication {
                application.open(url, options: [:]) { opened in
                    Task { @MainActor in
                        completion(opened)
                    }
                }
                return
            }
            responder = current.next
        }
        completion(false)
    }
}
