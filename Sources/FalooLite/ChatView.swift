import SwiftUI
import UIKit

/// A conversation with the loaded model, typed or spoken, to try it and to time real replies.
struct ChatView: View {
    let store: ModelStore
    @Bindable var check: ModelCheck
    @State private var draft = ""
    @State private var holding = false
    @FocusState private var writing: Bool
    @Environment(\.scenePhase) private var scenePhase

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
        .navigationTitle(check.partnerName.map { "Talk with \($0)" } ?? "Talk")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if check.voiceLoaded {
                    Button {
                        if check.audio.isSpeaking { check.stopSpeaking() }
                        check.speakReplies.toggle()
                        check.saveSettings()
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
            check.talkVisible = true
            await check.loadSpeech(
                recogniserFile: store.isReady(ModelCatalog.recogniser) ? store.url(for: ModelCatalog.recogniser.fileName) : nil,
                voiceFile: store.isReady(ModelCatalog.voice) ? store.url(for: ModelCatalog.voice.fileName) : nil)
        }
        .onDisappear { check.leaveTalk() }
        .onChange(of: scenePhase) {
            if scenePhase != .active { check.pauseTalk() }
        }
        .onChange(of: check.heardDraft) {
            guard let heard = check.heardDraft else { return }
            draft = heard
            check.heardDraft = nil
            writing = true
        }
    }

    private var introduction: String {
        var text = "Say something in Malagasy. "
        if let name = check.partnerName {
            text += "\(name) answers in a sentence or two and does not correct you unless you ask."
        } else {
            text += "The model answers in a sentence or two and does not correct you unless you ask."
        }
        if check.recogniserLoaded {
            switch check.talkMode {
            case .hold:
                text += " Hold the microphone while you speak, and let go when you have finished."
            case .pause:
                text += " Tap the microphone and speak; Lite sends what you said when you pause."
                if check.keepListening { text += " After each reply it listens again." }
            }
            if check.usesDuplex {
                text += " You can talk over the reply: start speaking, and the voice stops."
            } else {
                text += " You can speak at any time, even while the reply is being written or read."
            }
        }
        if let profile = check.profiles.current {
            text += " You are talking as \(profile.displayName)."
            text += " When you start a new conversation, what was said is noted so that the partner remembers it."
        }
        if !store.isReady(ModelCatalog.recogniser) || !store.isReady(ModelCatalog.voice) {
            text += " To speak and to hear the replies, get the speech recogniser and the voice on the Model check screen."
        }
        return text
    }

    @ViewBuilder private var status: some View {
        if check.listening, let since = check.listeningStarted {
            TimelineView(.periodic(from: since, by: 0.1)) { context in
                HStack(spacing: 10) {
                    Image(systemName: "waveform")
                    LevelMeter(level: check.audio.capture.current.level)
                    Text(String(format: "%.1f s", context.date.timeIntervalSince(since)))
                        .monospacedDigit()
                    Text(check.talkMode == .hold ? "Let go to send"
                         : (check.listeningOverPartner ? "Speak to cut in" : "Pause to send"))
                        .foregroundStyle(.secondary)
                    if check.talkMode == .pause {
                        Button("Cancel") { check.cancelListening() }
                    }
                }
                .font(.callout)
                .foregroundStyle(.red)
                .padding(.horizontal)
                .padding(.vertical, 6)
            }
        } else if let activity = check.speechActivity {
            HStack(spacing: 8) {
                ProgressView()
                Text(activity).foregroundStyle(.secondary)
            }
            .font(.callout)
            .padding(.vertical, 6)
        } else if check.remembering {
            HStack(spacing: 8) {
                ProgressView()
                Text("Noting what to remember of the last conversation").foregroundStyle(.secondary)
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

    private var microphoneIcon: some View {
        Image(systemName: check.listening ? "mic.circle.fill" : "mic.circle")
            .font(.system(size: 30))
            .foregroundStyle(check.listening ? Color.red : (check.canListen ? Color.accentColor : Color.secondary))
            .scaleEffect(check.listening ? 1.25 : 1)
            .animation(.easeOut(duration: 0.15), value: check.listening)
            .contentShape(Rectangle())
    }

    @ViewBuilder private var microphone: some View {
        switch check.talkMode {
        case .hold:
            // Hold to talk: the microphone listens while the finger is down.
            microphoneIcon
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
        case .pause:
            // Tap to talk; a tap while listening sends at once.
            Button {
                writing = false
                Task { await check.microphoneTapped() }
            } label: {
                microphoneIcon
            }
            .disabled(!check.canListen && !check.listening)
            .accessibilityLabel(check.listeningOverPartner ? "Cut in" : (check.listening ? "Send what you said" : "Speak"))
        }
    }
}

/// A small bar showing how loud the microphone hears the learner.
private struct LevelMeter: View {
    let level: Float

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.red.opacity(0.15))
                Capsule().fill(Color.red).frame(width: proxy.size.width * CGFloat(level))
            }
        }
        .frame(width: 60, height: 6)
        .accessibilityHidden(true)
    }
}

private struct MessageRow: View {
    let message: ModelCheck.Message
    let check: ModelCheck

    var body: some View {
        VStack(alignment: message.fromLearner ? .trailing : .leading, spacing: 4) {
            Text(message.text.isEmpty ? "…" : message.text + (message.cutOff ? " —" : ""))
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
            let seconds = heard.speechSeconds > 0 ? heard.speechSeconds : heard.audioSeconds
            return String(format: "Heard %.1f s of speech · written down in %.1f s", seconds, heard.milliseconds / 1000)
        }
        guard let stats = message.stats else { return nil }
        var parts = [String(format: "First word %.1f s · %.0f tokens/s", stats.firstTokenMilliseconds / 1000, stats.tokensPerSecond)]
        if let sound = message.firstSoundMilliseconds {
            parts.append(String(format: "voice %.1f s after you %@", sound / 1000, message.firstSoundAfterSpeech ? "stopped" : "sent"))
        }
        if message.cutOff { parts.append("cut off when you spoke") }
        return parts.joined(separator: " · ")
    }
}
