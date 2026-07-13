import SwiftUI
import ReplyLocalCore

/// Shows generated drafts with tone controls, regenerate, inline edit, copy,
/// and the Messages hand-off.
struct DraftsView: View {
    @ObservedObject var state: MobileAppState
    let conversation: ParsedConversation

    @State private var model: DraftsViewModel
    @Environment(\.scenePhase) private var scenePhase

    init(state: MobileAppState, conversation: ParsedConversation) {
        self.state = state
        self.conversation = conversation
        _model = State(initialValue: DraftsViewModel(conversation: conversation, state: state))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                replyingToCard
                aiNotice
                if let note = model.firstLoadNote {
                    Label(note, systemImage: "arrow.down.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                content
                if let status = state.statusMessage {
                    Label(status, systemImage: "info.circle.fill")
                        .font(.callout)
                        .foregroundStyle(.blue)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.blue.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                }
                PrivacyFooter()
                    .frame(maxWidth: .infinity)
                    .padding(.top, 4)
            }
            .padding()
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Drafts")
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .top) { controlBar }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { model.regenerate() } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .disabled(model.isGenerating)
                .accessibilityLabel("Regenerate")
            }
        }
        .task { model.startIfNeeded() }
        .onDisappear {
            model.cancel()
            state.statusMessage = nil
        }
        // Never run GPU inference while backgrounded (NFR-10): iOS rejects Metal
        // work from background apps and commonly kills them for it. cancel()
        // resets to .idle, so generation restarts cleanly on return to active.
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                model.startIfNeeded()
            } else {
                model.cancel()
            }
        }
    }

    // MARK: - Controls

    private var controlBar: some View {
        VStack(spacing: 8) {
            ToneSelectorView(selected: model.tone) { model.setTone($0) }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(DraftModifier.quickModifiers, id: \.self) { modifier in
                        ChipButton(
                            title: modifier.displayName,
                            systemImage: modifier.systemImage,
                            isSelected: model.modifiers.contains(modifier)
                        ) {
                            model.toggleModifier(modifier)
                        }
                    }
                }
                .padding(.horizontal)
            }
        }
        .padding(.vertical, 8)
        .background(.bar)
        .disabled(model.isGenerating)
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .idle, .preparing:
            loadingRow("Loading model…")
        case .failed(let message):
            failedView(message)
        case .generating, .done:
            if model.drafts.isEmpty {
                loadingRow(model.phase == .done ? "No drafts were produced. Try regenerate." : "Generating…")
            } else {
                draftList
            }
        }
    }

    private var draftList: some View {
        VStack(spacing: 14) {
            ForEach(model.drafts) { draft in
                DraftCardView(
                    draft: draft,
                    isStreaming: model.isGenerating,
                    onCopy: { model.copy(draft) },
                    onMessages: { model.openInMessages(draft) },
                    onSave: { model.updateText(draftID: draft.id, newText: $0) }
                )
            }
        }
    }

    private var replyingToCard: some View {
        Group {
            if let latest = conversation.latestIncoming {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Replying to")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Text(latest)
                        .font(.subheadline)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(12)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
            }
        }
    }

    private var aiNotice: some View {
        Label("AI-generated drafts — review before you send.", systemImage: "sparkles")
            .font(.caption)
            .foregroundStyle(.secondary)
    }

    private func loadingRow(_ title: String) -> some View {
        HStack(spacing: 10) {
            if model.isGenerating { ProgressView() }
            Text(title).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .center)
        .padding(.vertical, 32)
    }

    private func failedView(_ message: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle").font(.largeTitle).foregroundStyle(.secondary)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("Try again") { model.generate() }
                .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 32)
    }
}
