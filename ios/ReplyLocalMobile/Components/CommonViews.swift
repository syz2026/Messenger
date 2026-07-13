import SwiftUI

/// Persistent privacy reassurance (UX requirement, §9).
struct PrivacyFooter: View {
    var body: some View {
        Label("On-device · Offline-capable", systemImage: "lock.fill")
            .font(.footnote)
            .foregroundStyle(.secondary)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Runs on device and works offline. Your messages never leave this phone.")
    }
}

/// Marks content as AI-generated (FR-17).
struct AIBadge: View {
    var body: some View {
        Label("AI", systemImage: "sparkles")
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(.tint.opacity(0.15), in: Capsule())
            .foregroundStyle(.tint)
            .accessibilityLabel("AI generated")
    }
}

/// Pill-style toggle button used for tone presets and modifiers.
struct ChipButton: View {
    let title: String
    var systemImage: String?
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let systemImage {
                    Image(systemName: systemImage)
                }
                Text(title)
            }
            .font(.subheadline.weight(.medium))
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(
                isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(Color(.secondarySystemBackground)),
                in: Capsule()
            )
            .foregroundStyle(isSelected ? Color.white : Color.primary)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? [.isSelected, .isButton] : .isButton)
    }
}
