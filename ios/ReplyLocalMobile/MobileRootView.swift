import SwiftUI
import ReplyLocalCore

/// Main screen: paste/share a message, pick a tone, stream drafts, hand off.
struct MobileRootView: View {
    @ObservedObject var state: MobileAppState
    @State private var showSettings = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if state.engine == .demo { demoBanner }
                    else if state.engine == .gemmaCompact { gemmaBanner }
                    inputCard
                    tonePicker
                    modifierRow
                    generateRow
                    if let error = state.generationError { banner(error, icon: "exclamationmark.triangle.fill", tint: .orange) }
                    draftsSection
                    if let status = state.statusMessage { banner(status, icon: "info.circle.fill", tint: .blue) }
                }
                .padding(16)
            }
            .navigationTitle("ReplyLocal")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Label("On-device", systemImage: "lock.shield")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("All processing stays on this iPhone")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showSettings = true } label: { Image(systemName: "gearshape") }
                }
            }
            .sheet(isPresented: $showSettings) {
                MobileSettingsView(state: state)
            }
        }
    }

    // MARK: - Sections

    private var demoBanner: some View {
        banner(
            (state.modelUnavailableReason ?? "Apple Intelligence unavailable.") + " Showing demo drafts.",
            icon: "wrench.and.screwdriver",
            tint: .orange
        )
    }

    private var gemmaBanner: some View {
        banner(
            "Drafting with the compact on-device model (Gemma 1B). One draft at a time keeps memory low — use Regenerate for alternatives.",
            icon: "cpu",
            tint: .blue
        )
    }

    private var inputCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Message to reply to")
                .font(.subheadline.weight(.semibold))
            TextEditor(text: $state.inputText)
                .frame(minHeight: 88)
                .padding(8)
                .scrollContentBackground(.hidden)
                .background(.background, in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(.quaternary))
                .accessibilityLabel("Message to reply to")
            HStack {
                Button {
                    if let pasted = UIPasteboard.general.string {
                        state.inputText = pasted
                    }
                } label: {
                    Label("Paste", systemImage: "doc.on.clipboard")
                }
                .buttonStyle(.bordered)
                Text("Tip: share text from Messages to ReplyLocal, or paste it here.")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(14)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 12))
    }

    private var tonePicker: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Tone").font(.subheadline.weight(.semibold))
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(Tone.allCases) { tone in
                        Button {
                            state.tone = tone
                        } label: {
                            Label(tone.displayName, systemImage: tone.systemImage)
                                .font(.callout)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .background(
                                    state.tone == tone ? AnyShapeStyle(.tint) : AnyShapeStyle(.quaternary),
                                    in: Capsule()
                                )
                                .foregroundStyle(state.tone == tone ? .white : .primary)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private var modifierRow: some View {
        HStack(spacing: 8) {
            modifierChip("Shorter", .shorter)
            modifierChip("More formal", .moreFormal)
            modifierChip("Emoji", .addEmoji)
            Spacer()
        }
    }

    private func modifierChip(_ title: String, _ modifier: DraftModifier) -> some View {
        let isOn = state.activeModifiers.contains(modifier)
        return Button {
            state.toggle(modifier)
        } label: {
            Text(title)
                .font(.caption)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(isOn ? AnyShapeStyle(.tint.opacity(0.25)) : AnyShapeStyle(.quaternary), in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private var generateRow: some View {
        HStack(spacing: 10) {
            Button {
                state.generate()
            } label: {
                Label("Generate replies", systemImage: "sparkles")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .disabled(state.isGenerating || state.inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

            if !state.drafts.isEmpty || state.isGenerating {
                Button {
                    state.regenerate()
                } label: {
                    Image(systemName: "arrow.triangle.2.circlepath")
                }
                .buttonStyle(.bordered)
                .disabled(state.isGenerating)
                .accessibilityLabel("Regenerate")
            }
        }
    }

    @ViewBuilder
    private var draftsSection: some View {
        if state.isGenerating && state.drafts.isEmpty {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Generating on-device…").font(.caption).foregroundStyle(.secondary)
            }
        }
        VStack(spacing: 12) {
            ForEach(state.drafts) { draft in
                MobileDraftCard(
                    draft: draft,
                    isStreaming: state.isGenerating,
                    onEdit: { state.updateDraftText(draft.id, to: $0) },
                    onCopy: { state.copy(draft) },
                    onMessages: { state.insertInMessages(draft) }
                )
            }
        }
    }

    private func banner(_ text: String, icon: String, tint: Color) -> some View {
        Label(text, systemImage: icon)
            .font(.callout)
            .foregroundStyle(tint)
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
    }
}
