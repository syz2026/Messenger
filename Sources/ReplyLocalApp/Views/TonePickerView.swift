import SwiftUI
import ReplyLocalCore

/// Tone presets and one-tap modifiers (PRD §7.5, FR-9).
struct TonePickerView: View {
    @ObservedObject var state: AppState

    private let modifierOptions: [(DraftModifier, String, String)] = [
        (.shorter, "Shorter", "arrow.down.right.and.arrow.up.left"),
        (.longer, "Longer", "arrow.up.left.and.arrow.down.right"),
        (.moreFormal, "More formal", "text.badge.checkmark"),
        (.addEmoji, "Add emoji", "face.smiling"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Tone")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            FlowLayout(spacing: 6) {
                ForEach(Tone.allCases) { tone in
                    Chip(title: tone.displayName,
                         systemImage: tone.systemImage,
                         isOn: state.tone == tone) {
                        state.tone = tone
                    }
                }
            }

            Text("Adjust")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.top, 4)
            FlowLayout(spacing: 6) {
                ForEach(modifierOptions, id: \.1) { option in
                    Chip(title: option.1,
                         systemImage: option.2,
                         isOn: state.activeModifiers.contains(option.0)) {
                        state.toggle(option.0)
                    }
                }
                HStack(spacing: 4) {
                    Image(systemName: "globe")
                    TextField("Translate to…", text: $state.translateLanguage)
                        .textFieldStyle(.plain)
                        .frame(width: 110)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(.quaternary.opacity(0.4), in: Capsule())
            }
        }
    }
}

private struct Chip: View {
    let title: String
    let systemImage: String
    let isOn: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.caption.weight(.medium))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
        }
        .buttonStyle(.plain)
        .background(isOn ? AnyShapeStyle(.tint) : AnyShapeStyle(.quaternary.opacity(0.4)),
                    in: Capsule())
        .foregroundStyle(isOn ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
        .accessibilityAddTraits(isOn ? [.isSelected] : [])
    }
}

/// Simple wrapping layout for chips.
struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var rows: [[CGSize]] = [[]]
        var x: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x + size.width > maxWidth, !(rows.last?.isEmpty ?? true) {
                rows.append([]); x = 0
            }
            rows[rows.count - 1].append(size)
            x += size.width + spacing
        }
        let height = rows.reduce(0) { $0 + (($1.map(\.height).max() ?? 0)) } + spacing * CGFloat(max(rows.count - 1, 0))
        return CGSize(width: maxWidth == .infinity ? (rows.first?.reduce(0) { $0 + $1.width + spacing } ?? 0) : maxWidth,
                      height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let maxWidth = bounds.width
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x + size.width > bounds.minX + maxWidth, x > bounds.minX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}
