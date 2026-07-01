import Foundation
#if canImport(Darwin)
import Darwin
#endif
#if canImport(ApplicationServices)
import ApplicationServices
#endif

public enum PermissionStatus: String, Sendable, Equatable {
    case granted
    case denied
    /// Status can't be determined (e.g. no Messages database to probe).
    case unknown
}

/// The macOS permissions ReplyLocal asks for, with the plain-language copy the
/// onboarding flow shows (NFR-5, G6). Each is requested in context and the app
/// degrades gracefully when one is withheld.
public enum Permission: String, CaseIterable, Sendable, Identifiable, Hashable {
    case fullDiskAccess   // PERM-1
    case accessibility    // PERM-3

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .fullDiskAccess: return "Full Disk Access"
        case .accessibility:  return "Accessibility"
        }
    }

    public var systemImage: String {
        switch self {
        case .fullDiskAccess: return "externaldrive.badge.person.crop"
        case .accessibility:  return "accessibility"
        }
    }

    public var rationale: String {
        switch self {
        case .fullDiskAccess:
            return "Lets ReplyLocal read your conversations from the Messages database on this Mac so it can draft replies. The database is opened read-only and is never modified."
        case .accessibility:
            return "Lets ReplyLocal place a chosen draft into the Messages compose field, so you can review it and press Return yourself."
        }
    }

    /// What still works if the user declines (graceful degradation).
    public var degradedBehavior: String {
        switch self {
        case .fullDiskAccess:
            return "Without it, ReplyLocal can't read conversations automatically — you can still paste a message in and draft a reply."
        case .accessibility:
            return "Without it, ReplyLocal copies the draft to your clipboard so you can paste it into Messages."
        }
    }

    /// Deep link that opens the relevant System Settings privacy pane.
    public var settingsURLString: String {
        switch self {
        case .fullDiskAccess:
            return "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFilesAccess"
        case .accessibility:
            return "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        }
    }
}

/// Detects the status of the TCC permissions ReplyLocal relies on.
///
/// There is no public API to query Full Disk Access, so we probe by attempting a
/// read of the (TCC-protected) Messages database. Accessibility uses the public
/// `AXIsProcessTrusted()` API.
public struct PermissionsManager: Sendable {
    private let chatDBPath: String

    public init(chatDBPath: String = ChatDBMessageStore.defaultPath) {
        self.chatDBPath = chatDBPath
    }

    public func status(of permission: Permission) -> PermissionStatus {
        switch permission {
        case .fullDiskAccess: return fullDiskAccessStatus()
        case .accessibility:  return accessibilityStatus()
        }
    }

    public func fullDiskAccessStatus() -> PermissionStatus {
        #if canImport(Darwin)
        // Probe with open() first: under TCC denial even stat()/fileExists can fail,
        // which would mask a real .denied as .unknown. errno distinguishes the cases.
        let fd = open(chatDBPath, O_RDONLY)
        if fd >= 0 {
            close(fd)
            return .granted
        }
        return errno == ENOENT ? .unknown : .denied
        #else
        let fm = FileManager.default
        guard fm.fileExists(atPath: chatDBPath) else { return .unknown }
        return fm.isReadableFile(atPath: chatDBPath) ? .granted : .denied
        #endif
    }

    public func accessibilityStatus() -> PermissionStatus {
        #if canImport(ApplicationServices)
        return AXIsProcessTrusted() ? .granted : .denied
        #else
        return .unknown
        #endif
    }

    /// Triggers the system Accessibility prompt (adds the app to the list) if not
    /// already trusted. Returns the current trusted state.
    @discardableResult
    public func promptAccessibilityIfNeeded() -> Bool {
        #if canImport(ApplicationServices)
        // Value of kAXTrustedCheckOptionPrompt; referenced as a literal to avoid
        // touching the imported global var (Swift 6 concurrency).
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
        #else
        return false
        #endif
    }
}
