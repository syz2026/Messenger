import AppKit

/// Helpers for locating and activating the Messages app.
enum MessagesApp {
    static let bundleID = "com.apple.MobileSMS"

    @MainActor
    static func runningApplication() -> NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first
    }

    @MainActor
    static func activate() {
        if let app = runningApplication() {
            app.activate()
        } else if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration(), completionHandler: nil)
        }
    }

    /// Title of the frontmost Messages window (the focused conversation), read via
    /// Accessibility. Used by the global hotkey to identify the focused chat (Flow C).
    @MainActor
    static func frontmostConversationTitle() -> String? {
        guard let app = runningApplication() else { return nil }
        return AX.focusedWindowTitle(AXUIElementCreateApplication(app.processIdentifier))
    }
}
