import SwiftUI
import PhotosUI
import ReplyLocalCore

/// "Add a message" entry: paste/type text (FR-5) or pick a screenshot (FR-4).
struct InputCaptureView: View {
    @ObservedObject var state: MobileAppState

    @State private var photoItem: PhotosPickerItem? = nil
    @State private var showPrepare = false
    @FocusState private var textFocused: Bool

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                if state.engine == .demo {
                    engineBanner(
                        (state.modelUnavailableReason ?? "Apple Intelligence unavailable.") + " Showing demo drafts.",
                        icon: "wrench.and.screwdriver")
                } else if state.needsModelDownload {
                    modelBanner
                }
                pasteCard
                screenshotCard
                if let error = state.errorMessage {
                    errorBanner(error)
                }
                PrivacyFooter()
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.top, 4)
            }
            .padding()
        }
        .background(Color(.systemGroupedBackground))
        .scrollDismissesKeyboard(.interactively)
        .sheet(isPresented: $showPrepare) {
            NavigationStack {
                ModelPrepareView(state: state, onReady: { showPrepare = false })
                    .navigationTitle("Download model")
                    .navigationBarTitleDisplayMode(.inline)
            }
        }
    }

    private var pasteCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Message you received")
                .font(.headline)

            TextField("Paste or type the message you got…", text: $state.inputText, axis: .vertical)
                .lineLimit(3...8)
                .textFieldStyle(.plain)
                .padding(12)
                .background(Color(.tertiarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
                .focused($textFocused)
                .accessibilityLabel("Incoming message text")

            HStack {
                Button {
                    state.pasteFromClipboard()
                    textFocused = false
                } label: {
                    Label("Paste", systemImage: "doc.on.clipboard")
                }
                .buttonStyle(.bordered)

                Spacer()

                Button(action: {
                    textFocused = false
                    state.generateFromText()
                }) {
                    Label("Generate replies", systemImage: "sparkles")
                }
                .buttonStyle(.borderedProminent)
                .disabled(!state.canGenerateFromText)
            }
            Text("Tip: you can also share text from any app straight to ReplyLocal.")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding(16)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    private var screenshotCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Or use a screenshot")
                .font(.headline)
            Text("Pick a screenshot of the conversation. It's read on your device — the image never leaves your phone.")
                .font(.subheadline)
                .foregroundStyle(.secondary)

            PhotosPicker(selection: $photoItem, matching: .images) {
                Label("Choose a screenshot", systemImage: "photo.on.rectangle.angled")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .disabled(state.isProcessingImage)

            if state.isProcessingImage {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Reading screenshot…").foregroundStyle(.secondary)
                }
                .font(.subheadline)
            }
        }
        .padding(16)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16))
        .onChange(of: photoItem) { _, newItem in
            guard newItem != nil else { return }
            Task { @MainActor in
                await state.process(newItem)
                photoItem = nil
            }
        }
    }

    private var modelBanner: some View {
        Button {
            showPrepare = true
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.title2)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Download the model to start").font(.subheadline.weight(.semibold))
                    Text("One-time, ~1 GB (Gemma 3 1B compact). Runs fully offline after; drafts also work without it (downloaded on first use).")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.secondary)
            }
            .padding(14)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
    }

    private func engineBanner(_ text: String, icon: String) -> some View {
        Label(text, systemImage: icon)
            .font(.callout)
            .foregroundStyle(.orange)
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
    }

    private func errorBanner(_ message: String) -> some View {
        Label(message, systemImage: "exclamationmark.triangle")
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
    }
}
