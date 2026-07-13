import SwiftUI
import ReplyLocalCore

/// Always-visible tone picker (UX requirement, §9). Selecting a tone regenerates
/// drafts (FR-8).
struct ToneSelectorView: View {
    let selected: Tone
    let onSelect: (Tone) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Tone.allCases) { tone in
                    ChipButton(
                        title: tone.displayName,
                        systemImage: tone.systemImage,
                        isSelected: tone == selected
                    ) {
                        onSelect(tone)
                    }
                }
            }
            .padding(.horizontal)
            .padding(.vertical, 2)
        }
        .accessibilityLabel("Tone")
    }
}
