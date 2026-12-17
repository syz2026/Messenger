import SwiftUI
import ReplyLocalCore

/// Detail pane: shows the conversation being replied to, tone controls, and the
/// generated drafts (Flow B). Drafts stream in and can be edited, regenerated,
/// inserted, or copied.
struct DraftingPaneView: View {
    @ObservedObject var state: AppState

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                contextSection
                #if QWEN_ENABLED
                VStack(alignment: .leading, spacing: 6) {
                    Text("What do you want to say?").font(.headline)
                    TextField("Optional, e.g. decline and suggest Thursday", text: $state.replyIntent, axis: .vertical)
                        .textFieldStyle(.roundedBorder)
                        .lineLimit(1...3)
                        .disabled(state.isGenerating)
                    Text("Used on this Mac for this conversation. Check each draft before sending.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                #endif
                TonePickerView(state: state)
                actionRow
                if !state.usingRealModel { demoNote }
                if let hint = state.missingModelHint { banner(hint, icon: "arrow.down.circle.fill", tint: .blue) }
                if let error = state.generationError { banner(error, icon: "exclamationmark.triangle.fill", tint: .orange) }
                if state.accessibilityPermissionRequired { accessibilityBanner }
                draftsSection
                if let status = state.statusMessage,
                   !(state.accessibilityPermissionRequired && status == AppState.describe(.accessibilityPermissionRequired)) {
                    banner(status, icon: "info.circle.fill", tint: .blue)
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .navigationTitle(state.usingManualInput ? "Manual draft" : (state.selectedConversation?.title ?? "ReplyLocal"))
        .toolbar {
            ToolbarItem(placement: .automatic) { PrivacyBadge() }
        }
    }

    @ViewBuilder
    private var contextSection: some View {
        if state.usingManualInput {
            ManualInputView(state: state)
        } else if let conversation = state.selectedConversation {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Image(systemName: conversation.isGroup ? "person.3.fill" : "person.fill")
                        .foregroundStyle(.tint)
                    Text(conversation.title).font(.headline)
                }
                if let preview = conversation.lastMessagePreview {
                    let who = conversation.lastMessageDirection == .outgoing ? "You" : "Them"
                    Text("\(who): \(preview)")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 12))
        } else {
            Text("Select a conversation to draft a reply.")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 80)
        }
    }

    private var actionRow: some View {
        HStack(spacing: 10) {
            Button {
                state.generate()
            } label: {
                Label("Generate replies", systemImage: "sparkles")
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut("g", modifiers: .command)
            .disabled(state.isGenerating || state.isGenerateBlockedByMissingModel)

            if !state.drafts.isEmpty && !state.isGenerating {
                Button {
                    state.regenerate()
                } label: {
                    Label("Regenerate", systemImage: "arrow.triangle.2.circlepath")
                }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(state.isGenerating || state.isGenerateBlockedByMissingModel)
            }

            if state.isGenerating {
                Button("Stop") { state.stopGenerating() }.keyboardShortcut(.cancelAction)
                ProgressView().controlSize(.small)
                Text("Generating on-device…").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
        }
    }

    @ViewBuilder
    private var draftsSection: some View {
        if state.drafts.isEmpty && !state.isGenerating {
            EmptyView()
        } else {
            VStack(spacing: 12) {
                ForEach(state.drafts) { draft in
                    DraftCardView(
                        draft: draft,
                        isStreaming: state.isGenerating,
                        onEdit: { state.updateDraftText(draft.id, to: $0) },
                        onInsert: { state.insert(draft) },
                        onCopy: { copy(draft) }
                    )
                }
            }
        }
    }

    private var demoNote: some View {
        Label("Demo drafts (sample generator). Build with REPLYLOCAL_ENABLE_MLX=1 in full Xcode for real on-device Gemma.",
              systemImage: "wrench.and.screwdriver")
            .font(.caption)
            .foregroundStyle(.tertiary)
    }

    private var accessibilityBanner: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label {
                Text("ReplyLocal copied your draft to the clipboard. Grant Accessibility so Insert can paste directly into Messages.")
            } icon: {
                Image(systemName: "accessibility")
            }
            .font(.callout)
            .foregroundStyle(.orange)

            Button("Enable Accessibility") {
                state.openAccessibilitySettings()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
    }

    private func banner(_ text: String, icon: String, tint: Color) -> some View {
        Label(text, systemImage: icon)
            .font(.callout)
            .foregroundStyle(tint)
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
    }

    private func copy(_ draft: Draft) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(draft.text, forType: .string)
        state.statusMessage = "Copied to clipboard."
    }
}
