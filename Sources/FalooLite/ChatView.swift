import SwiftUI
import UIKit

/// A conversation with the loaded model, typed or spoken, to try it and to time real replies.
struct ChatView: View {
    let store: ModelStore
    @Bindable var check: ModelCheck
    @State private var draft = ""
    @State private var holding = false
    @FocusState private var writing: Bool

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        if check.messages.isEmpty {
                            Text(introduction)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .padding(.top, 24)
                        }
                        ForEach(check.messages) { message in
                            MessageRow(message: message, check: check)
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
            status
            Divider()
            HStack(alignment: .bottom, spacing: 10) {
                TextField("Message", text: $draft, axis: .vertical)
                    .lineLimit(1...5)
                    .focused($writing)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 18))
                if draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && check.recogniserLoaded {
                    microphone
                } else {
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
            }
            .padding(.horizontal)
            .padding(.vertical, 8)
        }
        .navigationTitle("Talk")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if check.voiceLoaded {
                    Button {
                        if check.audio.isSpeaking { check.stopSpeaking() }
                        check.speakReplies.toggle()
                        check.saveSpeechSettings()
                    } label: {
                        Image(systemName: check.speakReplies ? "speaker.wave.2.fill" : "speaker.slash")
                    }
                    .accessibilityLabel(check.speakReplies ? "Replies are read aloud" : "Replies are silent")
                }
                Button("New") { check.newConversation() }
                    .disabled(check.busy || check.messages.isEmpty)
            }
        }
        .task {
            await check.loadSpeech(
                recogniserFile: store.isReady(ModelCatalog.recogniser) ? store.url(for: ModelCatalog.recogniser.fileName) : nil,
                voiceFile: store.isReady(ModelCatalog.voice) ? store.url(for: ModelCatalog.voice.fileName) : nil)
        }
        .onDisappear {
            if check.listening { Task { await check.stopListening() } }
        }
    }

    private var introduction: String {
        var text = "Say something in Malagasy. The model answers in a sentence or two and does not correct you unless you ask."
        if check.recogniserLoaded { text += " Hold the microphone while you speak, and let go when you have finished." }
        if !store.isReady(ModelCatalog.recogniser) || !store.isReady(ModelCatalog.voice) {
            text += " To speak and to hear the replies, get the speech recogniser and the voice on the Model check screen."
        }
        return text
    }

    @ViewBuilder private var status: some View {
        if check.listening, let since = check.listeningStarted {
            TimelineView(.periodic(from: since, by: 0.1)) { context in
                Label(String(format: "Listening… %.1f s. Let go to send.", context.date.timeIntervalSince(since)),
                      systemImage: "waveform")
                    .font(.callout)
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
            }
        } else if let activity = check.speechActivity {
            HStack(spacing: 8) {
                ProgressView()
                Text(activity).foregroundStyle(.secondary)
            }
            .font(.callout)
            .padding(.vertical, 6)
        } else if let problem = check.speechError {
            Text(problem)
                .font(.callout)
                .foregroundStyle(.red)
                .multilineTextAlignment(.center)
                .padding(.horizontal)
                .padding(.vertical, 6)
        } else if check.audio.isSpeaking {
            Button {
                check.stopSpeaking()
            } label: {
                Label("Stop speaking", systemImage: "stop.circle")
            }
            .font(.callout)
            .padding(.vertical, 6)
        }
    }

    /// Hold to talk: the microphone listens while the finger is down.
    private var microphone: some View {
        Image(systemName: check.listening ? "mic.circle.fill" : "mic.circle")
            .font(.system(size: 30))
            .foregroundStyle(check.listening ? Color.red : (check.canListen ? Color.accentColor : Color.secondary))
            .scaleEffect(check.listening ? 1.25 : 1)
            .animation(.easeOut(duration: 0.15), value: check.listening)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        guard !holding, check.canListen else { return }
                        holding = true
                        writing = false
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        Task { await check.startListening() }
                    }
                    .onEnded { _ in
                        guard holding else { return }
                        holding = false
                        Task { await check.stopListening() }
                    })
            .accessibilityLabel("Hold to speak")
            .accessibilityAddTraits(.isButton)
    }
}

private struct MessageRow: View {
    let message: ModelCheck.Message
    let check: ModelCheck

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
                .contextMenu {
                    if !message.fromLearner && !message.failed && check.voiceLoaded && !message.text.isEmpty {
                        Button("Say it again", systemImage: "speaker.wave.2") { check.say(message.text) }
                    }
                }
            if let caption {
                Text(caption)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: message.fromLearner ? .trailing : .leading)
    }

    private var caption: String? {
        if let heard = message.heard {
            return String(format: "Heard %.1f s of speech · written down in %.1f s", heard.audioSeconds, heard.milliseconds / 1000)
        }
        guard let stats = message.stats else { return nil }
        var parts = [String(format: "First word %.1f s · %.0f tokens/s", stats.firstTokenMilliseconds / 1000, stats.tokensPerSecond)]
        if let sound = message.firstSoundMilliseconds {
            parts.append(String(format: "voice %.1f s after you %@", sound / 1000, message.firstSoundAfterSpeech ? "stopped" : "sent"))
        }
        return parts.joined(separator: " · ")
    }
}
