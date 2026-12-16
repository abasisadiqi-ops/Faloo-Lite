import SwiftUI
import UIKit

/// Voice-first primary screen. Opens directly on the partner with three selectable visual directions,
/// optional transcript sheet, optional typing bar, and quick partner/profile switching.
struct TalkView: View {
    let store: ModelStore
    @Bindable var check: ModelCheck
    let openLab: () -> Void

    @State private var showTranscript = false
    @State private var showPartnerSheet = false
    @State private var showKeyboard = false
    @State private var draft = ""
    @FocusState private var writing: Bool
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if !check.isLoaded && check.activity == nil {
                    setupSurface
                } else {
                    stage
                }

                if let problem = check.speechError ?? check.error {
                    Text(problem)
                        .font(.system(size: 14, weight: .medium, design: .rounded))
                        .foregroundStyle(.red)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 6)
                }

                if showKeyboard {
                    typeBar
                }

                bottomControls
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        showPartnerSheet = true
                    } label: {
                        HStack(spacing: 5) {
                            Text(check.partnerName ?? "Partner")
                                .font(.system(size: 16, weight: .semibold, design: .rounded))
                            Image(systemName: "chevron.down")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityLabel("Choose partner and profile")
                }

                ToolbarItem(placement: .principal) {
                    Menu {
                        ForEach(ModelCheck.TalkStyle.allCases) { style in
                            Button {
                                check.talkStyle = style
                                check.saveSettings()
                            } label: {
                                if check.talkStyle == style {
                                    Label(style.title, systemImage: "checkmark")
                                } else {
                                    Text(style.title)
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(check.talkStyle.title)
                                .font(.system(size: 14, weight: .medium, design: .rounded))
                                .foregroundStyle(.secondary)
                            Image(systemName: "arrow.left.arrow.right")
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityLabel("Switch visual direction")
                }

                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showTranscript = true
                    } label: {
                        Image(systemName: "text.alignleft")
                    }
                    .disabled(check.messages.isEmpty)
                    .accessibilityLabel("Transcript")
                }
            }
            .sheet(isPresented: $showTranscript) {
                TranscriptSheet(check: check)
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
            }
            .sheet(isPresented: $showPartnerSheet) {
                PartnerQuickSheet(check: check, openLab: {
                    showPartnerSheet = false
                    openLab()
                })
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
            }
            .task {
                check.talkVisible = true
                await check.autoLoadIfReady(store: store)
            }
            .onDisappear { check.leaveTalk() }
            .onChange(of: scenePhase) {
                if scenePhase != .active { check.pauseTalk() }
            }
            .onChange(of: check.heardDraft) {
                guard let heard = check.heardDraft else { return }
                draft = heard
                check.heardDraft = nil
                showKeyboard = true
                writing = true
            }
        }
    }

    // MARK: - Stage selection

    @ViewBuilder
    private var stage: some View {
        let input = TalkStageInput(
            phase: currentPhase,
            level: check.audio.capture.current.level,
            partnerName: check.partnerName ?? "Faʿloo",
            partnerSummary: check.persona?.summary,
            liveText: liveUtterance.text,
            fromLearner: liveUtterance.fromLearner,
            promptHint: promptHint,
            talkMode: check.talkMode,
            canInteract: check.canListen,
            isListening: check.listening,
            onTapPrimary: {
                writing = false
                Task { await check.microphoneTapped() }
            },
            onHoldStart: {
                writing = false
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                Task { await check.startListening() }
            },
            onHoldEnd: {
                Task { await check.stopListening() }
            }
        )

        switch check.talkStyle {
        case .horizon:
            HorizonStage(input: input)
        case .instrument:
            InstrumentStage(input: input)
        case .strata:
            StrataStage(input: input)
        }
    }

    private var currentPhase: PresencePhase {
        if check.activity != nil || check.speechActivity != nil { return .loading }
        if !check.isLoaded { return .setupNeeded }
        if check.remembering { return .remembering }
        if check.listeningOverPartner { return .listeningOverPartner }
        if check.listening { return .listening }
        if check.transcribing { return .transcribing }
        if check.audio.isSpeaking { return .speaking }
        if check.replying { return .thinking }
        return .idle
    }

    private var liveUtterance: (text: String, fromLearner: Bool) {
        if let last = check.messages.last, !last.text.isEmpty {
            return (last.text + (last.cutOff ? " —" : ""), last.fromLearner)
        }
        if check.messages.count >= 2 {
            let prev = check.messages[check.messages.count - 2]
            return (prev.text, prev.fromLearner)
        }
        return ("", false)
    }

    private var promptHint: String {
        if check.activity != nil || check.speechActivity != nil {
            return check.activity ?? check.speechActivity ?? "Getting ready…"
        }
        if !check.recogniserLoaded {
            return "Type below, or load speech models in Lab."
        }
        return check.talkMode == .hold
            ? "Hold to speak in Malagasy."
            : "Tap to speak in Malagasy."
    }

    // MARK: - Setup state when models are not yet downloaded or loaded

    private var setupSurface: some View {
        let readyLanguage = store.languageItems.first { $0.state == .ready }
        return VStack(spacing: 20) {
            Spacer()
            Text(check.partnerName ?? "Faʿloo Lite")
                .font(.system(size: 28, weight: .semibold, design: .rounded))
            if let ready = readyLanguage {
                Text("Models are on this phone and ready to load.")
                    .font(.system(size: 16, weight: .medium, design: .rounded))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 36)
                Button("Load and start talking") {
                    Task {
                        await check.load(fileName: ready.fileName, url: store.url(for: ready.fileName),
                                         sha256: store.sha256(for: ready.fileName))
                        await check.loadSpeech(
                            recogniserFile: store.isReady(ModelCatalog.recogniser) ? store.url(for: ModelCatalog.recogniser.fileName) : nil,
                            voiceFile: store.isReady(ModelCatalog.voice) ? store.url(for: ModelCatalog.voice.fileName) : nil)
                    }
                }
                .font(.system(size: 17, weight: .medium, design: .rounded))
                .buttonStyle(.borderedProminent)
            } else {
                Text("Download a language model and speech models in Lab to begin.")
                    .font(.system(size: 16, weight: .medium, design: .rounded))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 36)
                Button("Open Lab") { openLab() }
                    .font(.system(size: 17, weight: .medium, design: .rounded))
                    .buttonStyle(.borderedProminent)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Bottom controls & optional keyboard bar

    private var bottomControls: some View {
        HStack(spacing: 28) {
            Button {
                withAnimation(.easeOut(duration: 0.18)) {
                    showKeyboard.toggle()
                    if !showKeyboard { writing = false }
                }
            } label: {
                Image(systemName: showKeyboard ? "keyboard.chevron.compact.down" : "keyboard")
                    .font(.system(size: 19, weight: .medium))
                    .frame(width: 44, height: 44)
            }
            .foregroundStyle(showKeyboard ? Color.accentColor : Color.secondary)
            .accessibilityLabel(showKeyboard ? "Hide keyboard" : "Type a message")

            if check.audio.isSpeaking {
                Button {
                    check.stopSpeaking()
                } label: {
                    Image(systemName: "stop.circle")
                        .font(.system(size: 21, weight: .medium))
                        .frame(width: 44, height: 44)
                }
                .foregroundStyle(.primary)
                .accessibilityLabel("Stop voice")
            } else if check.voiceLoaded {
                Button {
                    check.speakReplies.toggle()
                    check.saveSettings()
                } label: {
                    Image(systemName: check.speakReplies ? "speaker.wave.2" : "speaker.slash")
                        .font(.system(size: 19, weight: .medium))
                        .frame(width: 44, height: 44)
                }
                .foregroundStyle(check.speakReplies ? Color.secondary : Color.primary)
                .accessibilityLabel(check.speakReplies ? "Mute replies" : "Unmute replies")
            }

            if check.listening && check.talkMode == .pause {
                Button {
                    check.cancelListening()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 18, weight: .medium))
                        .frame(width: 44, height: 44)
                }
                .foregroundStyle(.secondary)
                .accessibilityLabel("Cancel listening")
            }

            Button {
                check.newConversation()
            } label: {
                Image(systemName: "arrow.counterclockwise")
                    .font(.system(size: 18, weight: .medium))
                    .frame(width: 44, height: 44)
            }
            .foregroundStyle(.secondary)
            .disabled(check.busy || check.messages.isEmpty)
            .accessibilityLabel("New conversation")
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 6)
    }

    private var typeBar: some View {
        HStack(alignment: .bottom, spacing: 10) {
            TextField("Write in Malagasy…", text: $draft, axis: .vertical)
                .font(.system(size: 17, weight: .medium, design: .rounded))
                .lineLimit(1...4)
                .focused($writing)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
            Button {
                let text = draft
                draft = ""
                writing = false
                Task { await check.send(text) }
            } label: {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.system(size: 30))
            }
            .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !check.isLoaded || check.busy)
            .accessibilityLabel("Send")
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 4)
    }
}

// MARK: - Optional Transcript Sheet (clean typography, no chat bubbles or perf clutter)

private struct TranscriptSheet: View {
    let check: ModelCheck
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 22) {
                        ForEach(check.messages) { message in
                            VStack(alignment: .leading, spacing: 5) {
                                Text(message.fromLearner
                                     ? (check.profiles.current?.displayName ?? "You")
                                     : (check.partnerName ?? "Partner"))
                                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                                    .foregroundStyle(.secondary)

                                Text(message.text.isEmpty ? "…" : message.text + (message.cutOff ? " —" : ""))
                                    .font(.system(size: 19, weight: .medium, design: .rounded))
                                    .lineSpacing(6)
                                    .foregroundStyle(message.failed ? Color.red : Color.primary)
                                    .textSelection(.enabled)
                                    .onTapGesture {
                                        if !message.fromLearner && !message.failed && check.voiceLoaded && !message.text.isEmpty {
                                            check.say(message.text)
                                        }
                                    }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .id(message.id)
                        }
                    }
                    .padding(.horizontal, 22)
                    .padding(.vertical, 18)
                }
                .onAppear {
                    if let last = check.messages.last { proxy.scrollTo(last.id, anchor: .bottom) }
                }
            }
            .navigationTitle("Transcript")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

// MARK: - Partner & Quick Settings Sheet

private struct PartnerQuickSheet: View {
    @Bindable var check: ModelCheck
    let openLab: () -> Void
    @Environment(\.dismiss) private var dismiss

    private var talkingAs: Binding<UUID?> {
        Binding(get: { check.profiles.currentID }, set: { check.profiles.currentID = $0 })
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Partner") {
                    Picker("Person", selection: $check.personaID) {
                        Text("No persona").tag(String?.none)
                        ForEach(check.personas.personas) { persona in
                            Text(persona.name(gender: check.voiceIndex)).tag(String?.some(persona.id))
                        }
                    }
                    Picker("Voice", selection: $check.voiceIndex) {
                        ForEach(Voice.names.indices, id: \.self) { index in
                            Text(Voice.names[index]).tag(index)
                        }
                    }
                    .pickerStyle(.segmented)
                    if let persona = check.persona {
                        Text(persona.summary)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }

                Section("Talking as") {
                    Picker("Profile", selection: talkingAs) {
                        Text("Nobody in particular").tag(UUID?.none)
                        ForEach(check.profiles.profiles) { profile in
                            Text(profile.displayName).tag(UUID?.some(profile.id))
                        }
                    }
                }

                Section("Conversation") {
                    Picker("Direction", selection: $check.talkStyle) {
                        ForEach(ModelCheck.TalkStyle.allCases) { style in
                            Text(style.title).tag(style)
                        }
                    }
                    Text(check.talkStyle.summary)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Picker("Microphone", selection: $check.talkMode) {
                        ForEach(ModelCheck.TalkMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    Toggle("Short spoken replies", isOn: $check.conciseReplies)
                }

                Section {
                    Button("Models, speech tuning and diagnostics (Lab)") { openLab() }
                }
            }
            .navigationTitle("Partner")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
            .onChange(of: check.personaID) { check.partnerChanged() }
            .onChange(of: check.voiceIndex) { check.partnerChanged() }
            .onChange(of: check.profiles.currentID) { check.partnerChanged() }
            .onChange(of: check.talkStyle) { check.saveSettings() }
            .onChange(of: check.talkMode) { check.saveSettings() }
            .onChange(of: check.conciseReplies) { check.saveSettings() }
        }
    }
}
