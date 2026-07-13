import AppKit
import Carbon

/// Stage at which global hotkey registration failed.
enum HotkeyRegistrationStage: Sendable, Equatable {
    case installEventHandler
    case registerEventHotKey
}

/// Registration failure carrying the Carbon stage and `OSStatus`.
struct HotkeyRegistrationError: Error, Equatable, Sendable {
    let stage: HotkeyRegistrationStage
    let osStatus: OSStatus

    /// User-facing explanation suitable for `statusMessage`.
    var userFriendlyDescription: String {
        Self.message(for: osStatus, stage: stage)
    }

    static func message(for status: OSStatus, stage: HotkeyRegistrationStage) -> String {
        switch status {
        case OSStatus(eventHotKeyExistsErr):
            return "The shortcut is already reserved by another app."
        case OSStatus(paramErr):
            return "The shortcut could not be registered (invalid parameters)."
        case OSStatus(eventInternalErr):
            return "The shortcut could not be registered (internal event-system error)."
        default:
            let stageLabel = stage == .installEventHandler ? "event handler" : "hotkey"
            return "The shortcut could not be registered (\(stageLabel); system error \(status))."
        }
    }
}

/// Registers a system-wide hotkey via Carbon's RegisterEventHotKey (no extra
/// permission required, and it compiles under the Command Line Tools, unlike
/// SwiftUI-based hotkey packages). Default: ⌘⇧R.
@MainActor
final class GlobalHotkey {
    static let shared = GlobalHotkey()

    private var hotKeyRef: EventHotKeyRef?
    private var eventHandlerRef: EventHandlerRef?
    private var handler: (@MainActor () -> Void)?

    @discardableResult
    func register(keyCode: UInt32 = UInt32(kVK_ANSI_R),
                  modifiers: UInt32 = UInt32(cmdKey | shiftKey),
                  handler: @escaping @MainActor () -> Void) -> Result<Void, HotkeyRegistrationError> {
        unregister()
        self.handler = handler

        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                      eventKind: OSType(kEventHotKeyPressed))
        let installStatus = InstallEventHandler(GetApplicationEventTarget(), { _, _, userData -> OSStatus in
            guard let userData else { return noErr }
            let this = Unmanaged<GlobalHotkey>.fromOpaque(userData).takeUnretainedValue()
            DispatchQueue.main.async {
                MainActor.assumeIsolated { this.handler?() }
            }
            return noErr
        }, 1, &eventType, Unmanaged.passUnretained(self).toOpaque(), &eventHandlerRef)

        guard installStatus == noErr else {
            clearRegistrationState()
            return .failure(HotkeyRegistrationError(stage: .installEventHandler, osStatus: installStatus))
        }

        let hotKeyID = EventHotKeyID(signature: OSType(0x52_50_4C_4B), id: 1) // 'RPLK'
        let registerStatus = RegisterEventHotKey(keyCode, modifiers, hotKeyID,
                                                 GetApplicationEventTarget(), 0, &hotKeyRef)

        guard registerStatus == noErr else {
            if let eventHandlerRef {
                RemoveEventHandler(eventHandlerRef)
            }
            clearRegistrationState()
            return .failure(HotkeyRegistrationError(stage: .registerEventHotKey, osStatus: registerStatus))
        }

        return .success(())
    }

    func unregister() {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
            self.hotKeyRef = nil
        }
        if let eventHandlerRef {
            RemoveEventHandler(eventHandlerRef)
            self.eventHandlerRef = nil
        }
        handler = nil
    }

    private func clearRegistrationState() {
        hotKeyRef = nil
        eventHandlerRef = nil
        handler = nil
    }

    /// Human-readable shortcut for display.
    static let displayName = "⌘⇧R"
}
