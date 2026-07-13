import SwiftUI
import ReplyLocalCore

/// Lets the user confirm/correct what was read from a screenshot before drafting
/// (R4 mitigation). Reinforces the privacy model: only shows what was supplied.
struct ScreenshotReviewView: View {
    let conversation: ParsedConversation
    let onConfirm: (ParsedConversation) -> Void

    @State private var messages: [ConversationMessage]

    init(conversation: ParsedConversation, onConfirm: @escaping (ParsedConversation) -> Void) {
        self.conversation = conversation
        self.onConfirm = onConfirm
        _messages = State(initialValue: conversation.messages)
    }

    var body: some View {
        List {
            Section {
                ForEach($messages) { $message in
                    MessageEditRow(message: $message)
                }
                .onDelete { messages.remove(atOffsets: $0) }
            } header: {
                Text("Here's what I read")
            } footer: {
                Text("Fix any mistakes and mark who said what, then generate replies. Tag the message you're replying to as \u{201C}Them.\u{201D}")
            }
        }
        .navigationTitle("Review")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { EditButton() }
        }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 8) {
                Button {
                    onConfirm(ParsedConversation(messages: cleanedMessages, source: conversation.source))
                } label: {
                    Label("Generate replies", systemImage: "sparkles")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(!hasReplyableMessage)

                PrivacyFooter()
            }
            .padding()
            .background(.bar)
        }
    }

    private var cleanedMessages: [ConversationMessage] {
        messages.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    private var hasReplyableMessage: Bool {
        cleanedMessages.contains { $0.sender != .outgoing }
    }
}

private struct MessageEditRow: View {
    @Binding var message: ConversationMessage

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Menu {
                Picker("Who sent this", selection: $message.sender) {
                    Label("Them", systemImage: "person").tag(ConversationMessage.Sender.incoming)
                    Label("Me", systemImage: "person.fill").tag(ConversationMessage.Sender.outgoing)
                    Label("Not sure", systemImage: "questionmark").tag(ConversationMessage.Sender.unknown)
                }
            } label: {
                Label(label(for: message.sender), systemImage: icon(for: message.sender))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(message.sender == .outgoing ? Color.secondary : Color.accentColor)
            }
            .accessibilityLabel("Sender, currently \(label(for: message.sender))")

            TextField("Message", text: $message.text, axis: .vertical)
                .textFieldStyle(.plain)
        }
        .padding(.vertical, 4)
    }

    private func label(for sender: ConversationMessage.Sender) -> String {
        switch sender {
        case .incoming: return "Them"
        case .outgoing: return "Me"
        case .unknown: return "Not sure"
        }
    }

    private func icon(for sender: ConversationMessage.Sender) -> String {
        switch sender {
        case .incoming: return "person"
        case .outgoing: return "person.fill"
        case .unknown: return "questionmark.circle"
        }
    }
}
