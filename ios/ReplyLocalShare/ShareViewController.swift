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
            DispatchQueue.main.async {
                guard let self else { return }
                if let text, !text.isEmpty {
                    ShareInbox.write(text)
                    let opened = self.openMainApp()
                    self.statusLabel.text = opened
                        ? "Drafting in ReplyLocal…"
                        : "Saved. Open ReplyLocal to draft a reply."
                    DispatchQueue.main.asyncAfter(deadline: .now() + (opened ? 0.4 : 1.2)) {
                        self.extensionContext?.completeRequest(returningItems: nil)
                    }
                } else {
                    self.statusLabel.text = "No text found to share."
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                        self.extensionContext?.completeRequest(returningItems: nil)
                    }
                }
            }
        }
    }

    /// First plain-text (or URL, as a fallback) attachment in the share payload.
    private func extractSharedText(completion: @escaping (String?) -> Void) {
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
    /// invoke open(_:) selector-wise. Blocked in some contexts — the App Group
    /// inbox hand-off works either way.
    @discardableResult
    private func openMainApp() -> Bool {
        guard let url = URL(string: "replylocal://draft") else { return false }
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
