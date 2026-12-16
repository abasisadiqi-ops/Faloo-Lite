import SwiftUI
import UIKit

/// A text conversation with the loaded model, to try it and to time real replies.
struct ChatView: View {
    @Bindable var check: ModelCheck
    @State private var draft = ""
    @FocusState private var writing: Bool

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        if check.messages.isEmpty {
                            Text("Say something in Malagasy. The model answers in a sentence or two and does not correct you unless you ask.")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .padding(.top, 24)
                        }
                        ForEach(check.messages) { message in
                            MessageRow(message: message)
                                .id(message.id)
                        }
                    }
                    .padding()
                }
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: check.messages.last?.text) {
                    if let last = check.messages.last { proxy.scrollTo(last.id, anchor: .bottom) }
                }
            }
            Divider()
            HStack(alignment: .bottom, spacing: 10) {
                TextField("Message", text: $draft, axis: .vertical)
                    .lineLimit(1...5)
                    .focused($writing)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 18))
                Button {
                    let text = draft
                    draft = ""
                    Task { await check.send(text) }
                } label: {
                    Image(systemName: "arrow.up.circle.fill").font(.system(size: 30))
                }
                .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || check.busy)
                .accessibilityLabel("Send")
            }
            .padding(.horizontal)
            .padding(.vertical, 8)
        }
        .navigationTitle("Talk")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button("New") { check.newConversation() }
                .disabled(check.busy || check.messages.isEmpty)
        }
    }
}

private struct MessageRow: View {
    let message: ModelCheck.Message

    var body: some View {
        VStack(alignment: message.fromLearner ? .trailing : .leading, spacing: 4) {
            Text(message.text.isEmpty ? "…" : message.text)
                .textSelection(.enabled)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .foregroundStyle(message.failed ? Color.red : (message.fromLearner ? Color.white : Color.primary))
                .background(
                    message.fromLearner ? Color.accentColor : Color(.secondarySystemBackground),
                    in: RoundedRectangle(cornerRadius: 18))
            if let stats = message.stats {
                Text(String(format: "First word %.1f s · %.0f tokens/s", stats.firstTokenMilliseconds / 1000, stats.tokensPerSecond))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: message.fromLearner ? .trailing : .leading)
    }
}
