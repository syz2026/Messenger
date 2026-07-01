import SwiftUI
import AppKit
import ReplyLocalCore

/// Guided, one-at-a-time permission requests with plain-language rationale and a
/// clear note on what degrades if declined (PRD §7.6, G6, NFR-5).
struct PermissionsView: View {
    private let manager = PermissionsManager()
    @State private var statuses: [Permission: PermissionStatus] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Permissions")
                    .font(.title2.weight(.semibold))
                Text("ReplyLocal asks for each permission in context and works in a reduced way if you decline.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            ForEach(Permission.allCases) { permission in
                PermissionRow(
                    permission: permission,
                    status: statuses[permission] ?? .unknown,
                    openSettings: { openSettings(for: permission) }
                )
            }

        }
        .padding(24)
        .frame(width: 480)
        .onAppear(perform: refresh)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refresh()
        }
    }

    private func refresh() {
        for permission in Permission.allCases {
            statuses[permission] = manager.status(of: permission)
        }
    }

    private func openSettings(for permission: Permission) {
        if permission == .accessibility {
            manager.promptAccessibilityIfNeeded()
        }
        if let url = URL(string: permission.settingsURLString) {
            NSWorkspace.shared.open(url)
        }
    }
}

private struct PermissionRow: View {
    let permission: Permission
    let status: PermissionStatus
    let openSettings: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: permission.systemImage)
                .font(.title2)
                .frame(width: 28)
                .foregroundStyle(.tint)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(permission.title).font(.headline)
                    StatusBadge(status: status)
                }
                Text(permission.rationale)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if status != .granted {
                    Text(permission.degradedBehavior)
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: 8)

            if status != .granted {
                Button("Open Settings", action: openSettings)
                    .controlSize(.small)
            }
        }
        .padding(12)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 10))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(permission.title), \(status.accessibilityDescription)")
    }
}

private struct StatusBadge: View {
    let status: PermissionStatus

    var body: some View {
        Text(label)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(color.opacity(0.18), in: Capsule())
            .foregroundStyle(color)
    }

    private var label: String {
        switch status {
        case .granted: return "Granted"
        case .denied:  return "Not granted"
        case .unknown: return "Unknown"
        }
    }

    private var color: Color {
        switch status {
        case .granted: return .green
        case .denied:  return .orange
        case .unknown: return .secondary
        }
    }
}

private extension PermissionStatus {
    var accessibilityDescription: String {
        switch self {
        case .granted: return "granted"
        case .denied:  return "not granted"
        case .unknown: return "status unknown"
        }
    }
}
