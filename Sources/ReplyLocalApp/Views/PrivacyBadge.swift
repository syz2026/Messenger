import SwiftUI

/// Persistent, plain-language privacy indicator (PRD §9): everything runs locally.
struct PrivacyBadge: View {
    var compact = false

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "lock.shield.fill")
                .foregroundStyle(.green)
            if !compact {
                Text("On-device · Offline-capable")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .help("All drafting runs on your Mac. Your messages never leave this device.")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("On device and offline capable. Messages never leave this Mac.")
    }
}
