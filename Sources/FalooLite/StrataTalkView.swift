import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - Strata Palette

private struct StrataPalette {
    let s1: Color       // Identity band & lookup card
    let s2: Color       // Central spoken stage
    let s3: Color       // Elevated thumb dock
    let ink: Color      // Primary text
    let sub: Color      // Secondary text
    let muted: Color    // Recessed speaker labels
    let accent: Color   // Quiet mineral accent (warm gold in dark, slate in light)
    let live: Color     // Active microphone vermilion
    let hairline: Color

    init(scheme: ColorScheme) {
        if scheme == .dark {
            s1 = Color(red: 22.0 / 255.0, green: 26.0 / 255.0, blue: 33.0 / 255.0)
            s2 = Color(red: 16.0 / 255.0, green: 19.0 / 255.0, blue: 25.0 / 255.0)
            s3 = Color(red: 27.0 / 255.0, green: 32.0 / 255.0, blue: 41.0 / 255.0)
            ink = Color(red: 242.0 / 255.0, green: 244.0 / 255.0, blue: 248.0 / 255.0)
            sub = Color(red: 232.0 / 255.0, green: 238.0 / 255.0, blue: 248.0 / 255.0).opacity(0.58)
            muted = Color(red: 232.0 / 255.0, green: 238.0 / 255.0, blue: 248.0 / 255.0).opacity(0.38)
            accent = Color(red: 199.0 / 255.0, green: 169.0 / 255.0, blue: 126.0 / 255.0)
            live = Color(red: 217.0 / 255.0, green: 71.0 / 255.0, blue: 52.0 / 255.0)
            hairline = Color.white.opacity(0.08)
        } else {
            s1 = Color(red: 231.0 / 255.0, green: 235.0 / 255.0, blue: 240.0 / 255.0)
            s2 = Color(red: 244.0 / 255.0, green: 246.0 / 255.0, blue: 249.0 / 255.0)
            s3 = Color(red: 224.0 / 255.0, green: 229.0 / 255.0, blue: 236.0 / 255.0)
            ink = Color(red: 18.0 / 255.0, green: 24.0 / 255.0, blue: 34.0 / 255.0)
            sub = Color(red: 18.0 / 255.0, green: 24.0 / 255.0, blue: 34.0 / 255.0).opacity(0.56)
            muted = Color(red: 18.0 / 255.0, green: 24.0 / 255.0, blue: 34.0 / 255.0).opacity(0.38)
            accent = Color(red: 75.0 / 255.0, green: 100.0 / 255.0, blue: 125.0 / 255.0)
            live = Color(red: 217.0 / 255.0, green: 71.0 / 255.0, blue: 52.0 / 255.0)
            hairline = Color.black.opacity(0.08)
        }
    }
}

private enum TalkPhase: Equatable {
    case setupNeeded
    case loading
    case idle
    case listening
    case listeningOverPartner
    case transcribing
    case thinking
    case speaking
    case remembering

    var isLive: Bool {
        self == .listening || self == .listeningOverPartner
    }

    var isAnimated: Bool {
        switch self {
        case .idle, .setupNeeded: return false
        default: return true
        }
    }

    var statusLabel: String {
        switch self {
        case .setupNeeded: return "Setup"
        case .loading: return "Preparing"
        case .idle: return "Ready"
        case .listening: return "Listening…"
        case .listeningOverPartner: return "Speak to cut in"
        case .transcribing: return "Hearing…"
        case .thinking: return "Thinking"
        case .speaking: return "Speaking"
        case .remembering: return "Noting"
        }
    }
}

private struct WordSelection: Equatable {
    let tokenID: String
    let displayWord: String
    let normalized: String
    let result: LookupResult?
}

// MARK: - Main Strata Talk Screen

/// Full-screen voice-first screen built in three architectural mineral strata:
/// 1) Quiet identity & woven rhythm header
/// 2) Generous spoken typography with tap-any-word offline lookup peek
/// 3) Softly elevated tactile thumb dock with optional typing bar
struct StrataTalkView: View {
    let store: ModelStore
    @Bindable var check: ModelCheck

    @State private var showTranscript = false
    @State private var showPartnerSheet = false
    @State private var showLab = false
    @State private var showKeyboard = false
    @State private var importingJSON = false
    @State private var importNotice: String?
    @State private var draft = ""
    @State private var holding = false
    @State private var selection: WordSelection?

    @FocusState private var writing: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.scenePhase) private var scenePhase

    private var palette: StrataPalette { StrataPalette(scheme: scheme) }
    private var phase: TalkPhase { currentPhase }
    private var activeAccent: Color { phase.isLive ? palette.live : palette.accent }

    var body: some View {
        VStack(spacing: 0) {
            identityStratum
            stageStratum
            dockStratum
        }
        .background(palette.s2.ignoresSafeArea())
        .sheet(isPresented: $showTranscript) {
            StrataTranscriptSheet(
                check: check,
                onImportLexicon: {
                    showTranscript = false
                    Task {
                        try? await Task.sleep(for: .milliseconds(250))
                        importingJSON = true
                    }
                }
            )
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showPartnerSheet) {
            StrataPartnerSheet(
                check: check,
                onImportJSON: {
                    showPartnerSheet = false
                    Task {
                        try? await Task.sleep(for: .milliseconds(250))
                        importingJSON = true
                    }
                },
                onOpenLab: {
                    showPartnerSheet = false
                    Task {
                        try? await Task.sleep(for: .milliseconds(250))
                        showLab = true
                    }
                }
            )
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showLab) {
            ModelCheckView(store: store, check: check, onDismiss: { showLab = false })
        }
        .fileImporter(isPresented: $importingJSON, allowedContentTypes: [.json]) { result in
            guard case .success(let url) = result else { return }
            importNotice = check.importJSON(from: url)
            if importNotice == nil, let current = selection {
                // Re-evaluate the selected word immediately against the newly imported lexicon.
                let hit = check.lexicon.lookup(current.displayWord)
                selection = WordSelection(
                    tokenID: current.tokenID,
                    displayWord: current.displayWord,
                    normalized: current.normalized,
                    result: hit
                )
            }
        }
        .task {
            check.talkVisible = true
            await check.autoLoadIfReady(store: store)
        }
        .onDisappear { check.leaveTalk() }
        .onChange(of: showLab) {
            if showLab {
                check.leaveTalk()
            } else {
                check.talkVisible = true
            }
        }
        .onChange(of: scenePhase) {
            if scenePhase != .active { check.pauseTalk() }
        }
        .onChange(of: check.heardDraft) {
            guard let heard = check.heardDraft else { return }
            draft = heard
            check.heardDraft = nil
            withAnimation(.easeOut(duration: 0.18)) { showKeyboard = true }
            writing = true
        }
        .onChange(of: activeMessage?.id) {
            if selection != nil {
                withAnimation(.easeOut(duration: 0.16)) { selection = nil }
            }
        }
    }

    // MARK: - Stratum 1: Identity & Woven Rhythm Band

    private var identityStratum: some View {
        HStack(alignment: .center, spacing: 12) {
            Button {
                showPartnerSheet = true
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text(check.partnerName ?? "Faʿloo")
                            .font(.system(size: 18, weight: .semibold, design: .rounded))
                            .foregroundStyle(palette.ink)
                            .lineLimit(1)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(palette.sub)
                    }
                    Text(partnerSubtitle)
                        .font(.system(size: 12.5, weight: .medium, design: .rounded))
                        .foregroundStyle(palette.sub)
                        .lineLimit(1)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Choose partner and profile")

            Spacer(minLength: 8)

            HStack(spacing: 12) {
                WovenRhythmBars(
                    phase: phase,
                    level: check.audio.capture.current.level,
                    accent: activeAccent
                )
                Button {
                    showLab = true
                } label: {
                    Text("Lab")
                        .font(.system(size: 13, weight: .medium, design: .rounded))
                        .foregroundStyle(palette.sub)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(palette.s2, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Open Lab")
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 10)
        .padding(.bottom, 14)
        .background(palette.s1.ignoresSafeArea(edges: .top))
        .overlay(alignment: .bottom) {
            Rectangle().fill(palette.hairline).frame(height: 0.5)
        }
    }

    private var partnerSubtitle: String {
        if let summary = check.persona?.summary, !summary.isEmpty {
            return summary
        }
        if let profile = check.profiles.current {
            return "Talking with \(profile.displayName)"
        }
        return check.isLoaded ? "Everyday conversation" : "Open Lab to choose a model"
    }

    // MARK: - Stratum 2: Generous Spoken Stage + Quiet Reference Peek

    private var stageStratum: some View {
        Group {
            if !check.isLoaded && check.activity == nil {
                setupSurface
            } else {
                activeStage
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.s2)
    }

    private var activeStage: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let previous = previousMessage, !previous.text.isEmpty {
                Button {
                    showTranscript = true
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(previous.fromLearner
                             ? (check.profiles.current?.displayName ?? "You")
                             : (check.partnerName ?? "Partner"))
                            .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                            .foregroundStyle(palette.muted)
                        Text(previous.text)
                            .font(.system(size: 15.5, weight: .medium, design: .rounded))
                            .lineSpacing(4)
                            .foregroundStyle(palette.sub)
                            .lineLimit(3)
                            .multilineTextAlignment(.leading)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 24)
                .padding(.top, 18)
                .padding(.bottom, 8)
            }

            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 8) {
                            Text(stageCaption)
                                .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                                .foregroundStyle(activeAccent)
                            Spacer()
                            if let active = activeMessage, !active.fromLearner, !active.failed,
                               !active.text.isEmpty, check.voiceLoaded, !check.audio.isSpeaking {
                                Button {
                                    check.say(active.text)
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: "speaker.wave.2")
                                            .font(.system(size: 11.5, weight: .medium))
                                        Text("Replay")
                                            .font(.system(size: 12, weight: .medium, design: .rounded))
                                    }
                                    .foregroundStyle(palette.sub)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 4)
                                    .background(palette.s1, in: Capsule())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Replay last reply")
                            }
                        }

                        if let active = activeMessage, !active.text.isEmpty {
                            let displayed = active.text + (active.cutOff ? " —" : "")
                            if active.failed {
                                Text(displayed)
                                    .font(.system(size: 18, weight: .medium, design: .rounded))
                                    .lineSpacing(5)
                                    .foregroundStyle(palette.live)
                            } else {
                                TappableUtteranceView(
                                    text: displayed,
                                    messageKey: active.id.uuidString,
                                    lexicon: check.lexicon,
                                    selectedTokenID: selection?.tokenID,
                                    palette: palette,
                                    accent: activeAccent,
                                    fontSize: active.fromLearner ? 20 : 23,
                                    onTapWord: handleWordTap
                                )
                            }
                        } else if phase == .thinking || phase == .transcribing || phase == .loading {
                            Text("…")
                                .font(.system(size: 28, weight: .medium, design: .rounded))
                                .foregroundStyle(palette.sub)
                        } else {
                            VStack(alignment: .leading, spacing: 8) {
                                Text(promptHint)
                                    .font(.system(size: 21, weight: .medium, design: .rounded))
                                    .lineSpacing(6)
                                    .foregroundStyle(palette.sub)
                                if check.lexicon.isLoaded {
                                    Text("Tap any underlined word for offline lookup.")
                                        .font(.system(size: 13.5, weight: .medium, design: .rounded))
                                        .foregroundStyle(palette.muted)
                                }
                            }
                        }

                        Color.clear.frame(height: 1).id("stage-bottom")
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 24)
                    .padding(.vertical, 20)
                }
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: activeMessage?.text) {
                    proxy.scrollTo("stage-bottom", anchor: .bottom)
                }
            }

            if let selection {
                LookupPeekCard(
                    selection: selection,
                    lexiconLoaded: check.lexicon.isLoaded,
                    palette: palette,
                    onImportLexicon: { importingJSON = true },
                    onDismiss: {
                        withAnimation(.easeOut(duration: 0.16)) { self.selection = nil }
                    }
                )
                .padding(.horizontal, 18)
                .padding(.bottom, 14)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
    }

    private var setupSurface: some View {
        let readyLanguage = store.languageItems.first { $0.state == .ready }
        return VStack(alignment: .leading, spacing: 18) {
            Spacer()
            Text(check.partnerName ?? "Faʿloo Lite")
                .font(.system(size: 30, weight: .semibold, design: .rounded))
                .foregroundStyle(palette.ink)
            if let ready = readyLanguage {
                Text("Your language model is on this phone and ready to load.")
                    .font(.system(size: 16.5, weight: .medium, design: .rounded))
                    .lineSpacing(5)
                    .foregroundStyle(palette.sub)
                Button {
                    Task {
                        await check.load(
                            fileName: ready.fileName,
                            url: store.url(for: ready.fileName),
                            sha256: store.sha256(for: ready.fileName)
                        )
                        await check.loadSpeech(
                            recogniserFile: store.isReady(ModelCatalog.recogniser) ? store.url(for: ModelCatalog.recogniser.fileName) : nil,
                            voiceFile: store.isReady(ModelCatalog.voice) ? store.url(for: ModelCatalog.voice.fileName) : nil
                        )
                    }
                } label: {
                    Text("Load and start talking")
                        .font(.system(size: 16, weight: .semibold, design: .rounded))
                        .foregroundStyle(palette.s2)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 13)
                        .background(palette.ink, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(.plain)
            } else {
                Text("Download a language model and speech models in Lab to begin.")
                    .font(.system(size: 16.5, weight: .medium, design: .rounded))
                    .lineSpacing(5)
                    .foregroundStyle(palette.sub)
                Button {
                    showLab = true
                } label: {
                    Text("Open Lab")
                        .font(.system(size: 16, weight: .semibold, design: .rounded))
                        .foregroundStyle(palette.s2)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 13)
                        .background(palette.ink, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(.plain)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 28)
    }

    // MARK: - Stratum 3: Softly Elevated Thumb Dock

    private var dockStratum: some View {
        VStack(spacing: 10) {
            if let problem = importNotice ?? check.speechError ?? check.error {
                Text(problem)
                    .font(.system(size: 13, weight: .medium, design: .rounded))
                    .foregroundStyle(palette.live)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 4)
            }

            if showKeyboard {
                typeBar
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            primaryVoiceControl

            footerActions
        }
        .padding(.horizontal, 18)
        .padding(.top, 14)
        .padding(.bottom, 10)
        .background(palette.s3.ignoresSafeArea(edges: .bottom))
        .overlay(alignment: .top) {
            Rectangle().fill(palette.hairline).frame(height: 0.5)
        }
    }

    private var typeBar: some View {
        HStack(alignment: .bottom, spacing: 10) {
            TextField("Write a message…", text: $draft, axis: .vertical)
                .font(.system(size: 16.5, weight: .medium, design: .rounded))
                .foregroundStyle(palette.ink)
                .lineLimit(1...4)
                .focused($writing)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(palette.s2, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(palette.hairline, lineWidth: 1)
                )

            Button {
                let text = draft
                draft = ""
                writing = false
                importNotice = nil
                Task { await check.send(text) }
            } label: {
                Image(systemName: "arrow.up")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(palette.s2)
                    .frame(width: 40, height: 40)
                    .background(
                        canSendDraft ? activeAccent : palette.muted,
                        in: Circle()
                    )
            }
            .buttonStyle(.plain)
            .disabled(!canSendDraft)
            .accessibilityLabel("Send")
        }
    }

    private var canSendDraft: Bool {
        !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && check.isLoaded && !check.busy
    }

    @ViewBuilder
    private var primaryVoiceControl: some View {
        let enabled = check.canListen || check.listening
        let label = primaryButtonLabel
        let bg: Color = phase.isLive
            ? palette.live
            : (enabled ? palette.ink : palette.ink.opacity(0.22))
        let fg: Color = phase.isLive
            ? .white
            : (enabled ? palette.s2 : palette.sub)
        let dot: Color = phase.isLive ? .white : (enabled ? palette.accent : palette.muted)

        let surface = HStack(spacing: 10) {
            Circle()
                .fill(dot)
                .frame(width: 9, height: 9)
                .scaleEffect(phase.isLive ? 1.18 : 1.0)
                .animation(.easeInOut(duration: 0.25), value: phase.isLive)
            Text(label)
                .font(.system(size: 15.5, weight: .semibold, design: .rounded))
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
        .foregroundStyle(fg)
        .frame(maxWidth: .infinity)
        .frame(height: 54)
        .background(bg, in: RoundedRectangle(cornerRadius: 16, style: .continuous))

        if !check.recogniserLoaded {
            Button {
                if !check.isLoaded {
                    showLab = true
                } else {
                    withAnimation(.easeOut(duration: 0.18)) {
                        showKeyboard = true
                        writing = true
                    }
                }
            } label: {
                surface
            }
            .buttonStyle(.plain)
        } else if check.talkMode == .hold {
            surface
                .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { _ in
                            guard !holding, check.canListen else { return }
                            holding = true
                            writing = false
                            importNotice = nil
                            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                            Task { await check.startListening() }
                        }
                        .onEnded { _ in
                            guard holding else { return }
                            holding = false
                            Task { await check.stopListening() }
                        }
                )
                .accessibilityLabel(label)
                .accessibilityAddTraits(.isButton)
        } else {
            Button {
                writing = false
                importNotice = nil
                Task { await check.microphoneTapped() }
            } label: {
                surface
            }
            .buttonStyle(.plain)
            .disabled(!enabled)
            .accessibilityLabel(label)
        }
    }

    private var footerActions: some View {
        HStack {
            footerButton(
                title: check.messages.isEmpty ? "Transcript" : "Transcript (\(check.messages.count))",
                active: false,
                disabled: check.messages.isEmpty
            ) {
                showTranscript = true
            }

            Spacer(minLength: 4)

            footerButton(
                title: showKeyboard ? "Hide keys" : "Type",
                active: showKeyboard,
                disabled: false
            ) {
                withAnimation(.easeOut(duration: 0.18)) {
                    showKeyboard.toggle()
                    writing = showKeyboard
                }
            }

            Spacer(minLength: 4)

            if check.listening && check.talkMode == .pause {
                footerButton(title: "Cancel", active: true, disabled: false) {
                    check.cancelListening()
                }
            } else if check.audio.isSpeaking {
                footerButton(title: "Stop", active: true, disabled: false) {
                    check.stopSpeaking()
                }
            } else if check.voiceLoaded {
                footerButton(
                    title: check.speakReplies ? "Mute" : "Unmute",
                    active: !check.speakReplies,
                    disabled: false
                ) {
                    check.speakReplies.toggle()
                    check.saveSettings()
                }
            } else {
                footerButton(title: "Audio", active: false, disabled: false) {
                    showLab = true
                }
            }

            Spacer(minLength: 4)

            footerButton(
                title: "New",
                active: false,
                disabled: check.busy || check.messages.isEmpty
            ) {
                selection = nil
                importNotice = nil
                check.newConversation()
            }
        }
        .padding(.horizontal, 6)
    }

    private func footerButton(
        title: String,
        active: Bool,
        disabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13, weight: active ? .semibold : .medium, design: .rounded))
                .foregroundStyle(
                    disabled ? palette.muted.opacity(0.55)
                        : (active ? activeAccent : palette.sub)
                )
                .frame(minHeight: 36)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
    }

    // MARK: - Helpers & Derived State

    private var currentPhase: TalkPhase {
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

    private var activeMessage: ModelCheck.Message? {
        if let last = check.messages.last, !last.text.isEmpty {
            return last
        }
        if check.messages.count >= 2 {
            return check.messages[check.messages.count - 2]
        }
        return check.messages.last
    }

    private var previousMessage: ModelCheck.Message? {
        guard let active = activeMessage,
              let idx = check.messages.lastIndex(where: { $0.id == active.id }),
              idx > 0 else { return nil }
        return check.messages[idx - 1]
    }

    private var stageCaption: String {
        if phase == .idle, let active = activeMessage {
            return active.fromLearner
                ? (check.profiles.current?.displayName ?? "You")
                : (check.partnerName ?? "Partner")
        }
        return phase.statusLabel
    }

    private var primaryButtonLabel: String {
        if let activity = check.activity ?? check.speechActivity {
            return activity
        }
        if check.remembering { return "Noting conversation…" }
        if check.transcribing { return "Writing down what you said…" }
        if !check.isLoaded { return "Open Lab to load a model" }
        if !check.recogniserLoaded { return "Type a message" }
        switch phase {
        case .listeningOverPartner:
            return "Speak or tap to cut in"
        case .listening:
            return check.talkMode == .hold ? "Listening — let go to send" : "Listening — tap to send"
        case .speaking:
            return check.talkMode == .hold ? "Hold to cut in" : "Tap or speak to cut in"
        case .thinking:
            return "Thinking…"
        default:
            return check.talkMode == .hold ? "Hold to speak" : "Tap to speak"
        }
    }

    private var promptHint: String {
        if let activity = check.activity ?? check.speechActivity {
            return activity
        }
        if !check.recogniserLoaded {
            return "Type below, or load speech models in Lab."
        }
        return check.talkMode == .hold
            ? "Hold below and speak naturally."
            : "Tap below and speak naturally."
    }

    private func handleWordTap(tokenID: String, rawWord: String, nextWord: String?) {
        let normalized = LookupStore.normalize(rawWord)
        guard !normalized.isEmpty else { return }
        UISelectionFeedbackGenerator().selectionChanged()
        if selection?.tokenID == tokenID {
            withAnimation(.easeOut(duration: 0.16)) { selection = nil }
            return
        }
        let result = check.lexicon.lookup(rawWord, nextWord: nextWord)
        withAnimation(.easeOut(duration: 0.18)) {
            selection = WordSelection(
                tokenID: tokenID,
                displayWord: rawWord,
                normalized: normalized,
                result: result
            )
        }
    }
}

// MARK: - Woven Rhythm Indicator (Stratum 1)

private struct WovenRhythmBars: View {
    let phase: TalkPhase
    let level: Float
    let accent: Color

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let baseHeights: [Double] = [0.45, 0.85, 0.60, 1.00, 0.70, 0.90, 0.42]

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !phase.isAnimated || reduceMotion)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            HStack(alignment: .center, spacing: 3) {
                ForEach(baseHeights.indices, id: \.self) { idx in
                    Capsule(style: .continuous)
                        .fill(accent)
                        .opacity(phase == .idle || phase == .setupNeeded ? 0.34 : 0.92)
                        .frame(width: 3, height: barHeight(index: idx, time: t))
                }
            }
            .frame(height: 20)
        }
        .accessibilityHidden(true)
    }

    private func barHeight(index: Int, time: Double) -> CGFloat {
        let base = baseHeights[index]
        switch phase {
        case .idle, .setupNeeded:
            return 4
        case .loading, .remembering, .transcribing, .thinking:
            if reduceMotion { return CGFloat(6 + base * 6) }
            let wave = 0.5 + 0.5 * sin(time * 2.8 + Double(index) * 0.65)
            return CGFloat(5 + wave * base * 9)
        case .speaking:
            if reduceMotion { return CGFloat(7 + base * 10) }
            let wave = 0.45 + 0.55 * sin(time * 5.2 + Double(index) * 0.9)
            return CGFloat(5 + wave * base * 13)
        case .listening, .listeningOverPartner:
            let energy = min(max(Double(level) * 2.2, 0.25), 1.0)
            let motion = reduceMotion ? 0.8 : (0.55 + 0.45 * sin(time * 6.5 + Double(index) * 1.1))
            return CGFloat(6 + energy * motion * base * 14)
        }
    }
}

// MARK: - Tappable Word-Wrapped Utterance

private struct TappableUtteranceView: View {
    let text: String
    let messageKey: String
    let lexicon: LookupStore
    let selectedTokenID: String?
    let palette: StrataPalette
    let accent: Color
    let fontSize: CGFloat
    let onTapWord: (_ tokenID: String, _ rawWord: String, _ nextWord: String?) -> Void

    var body: some View {
        let paragraphs = text.components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(paragraphs.enumerated()), id: \.offset) { pIndex, paragraph in
                let words = paragraph.split(whereSeparator: \.isWhitespace).map(String.init)
                WordWrapLayout(horizontalSpacing: 6, verticalSpacing: 7) {
                    ForEach(Array(words.enumerated()), id: \.offset) { wIndex, word in
                        let nextWord = wIndex + 1 < words.count ? words[wIndex + 1] : nil
                        let tokenID = "\(messageKey)-\(pIndex)-\(wIndex)"
                        let known = lexicon.knows(word, nextWord: nextWord)
                        let isSelected = selectedTokenID == tokenID

                        Button {
                            onTapWord(tokenID, word, nextWord)
                        } label: {
                            Text(word)
                                .font(.system(size: fontSize, weight: .medium, design: .rounded))
                                .tracking(-0.2)
                                .foregroundStyle(palette.ink)
                                .padding(.vertical, 1)
                                .background {
                                    if isSelected {
                                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                                            .fill(accent.opacity(0.22))
                                            .padding(.horizontal, -4)
                                    }
                                }
                                .overlay(alignment: .bottom) {
                                    if known {
                                        DottedUnderline(color: isSelected ? accent : accent.opacity(0.62))
                                            .frame(height: 2)
                                            .offset(y: 1)
                                    }
                                }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }
}

private struct DottedUnderline: View {
    let color: Color

    var body: some View {
        GeometryReader { proxy in
            Path { path in
                path.move(to: CGPoint(x: 0, y: 1))
                path.addLine(to: CGPoint(x: proxy.size.width, y: 1))
            }
            .stroke(color, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: [2, 3]))
        }
        .allowsHitTesting(false)
    }
}

/// Flow layout that wraps individual tappable words cleanly across lines without clipping.
private struct WordWrapLayout: Layout {
    var horizontalSpacing: CGFloat = 6
    var verticalSpacing: CGFloat = 7

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard !subviews.isEmpty else { return .zero }
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var usedWidth: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(ProposedViewSize(width: maxWidth, height: nil))
            if x > 0 && x + size.width > maxWidth {
                usedWidth = max(usedWidth, x - horizontalSpacing)
                x = 0
                y += rowHeight + verticalSpacing
                rowHeight = 0
            }
            x += size.width + horizontalSpacing
            rowHeight = max(rowHeight, size.height)
        }
        usedWidth = max(usedWidth, max(0, x - horizontalSpacing))
        return CGSize(width: proposal.width ?? usedWidth, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard !subviews.isEmpty else { return }
        let maxWidth = bounds.width
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(ProposedViewSize(width: maxWidth, height: nil))
            if x > bounds.minX && (x - bounds.minX) + size.width > maxWidth {
                x = bounds.minX
                y += rowHeight + verticalSpacing
                rowHeight = 0
            }
            subview.place(
                at: CGPoint(x: x, y: y),
                anchor: .topLeading,
                proposal: ProposedViewSize(width: min(size.width, maxWidth), height: size.height)
            )
            x += size.width + horizontalSpacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

// MARK: - Quiet Lookup Peek Card (Layer 3 On-Demand Reference)

private struct LookupPeekCard: View {
    let selection: WordSelection
    let lexiconLoaded: Bool
    let palette: StrataPalette
    let onImportLexicon: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if let result = selection.result {
                    Text(result.entry.word)
                        .font(.system(size: 15.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(palette.ink)
                    if let pos = result.entry.pos, !pos.isEmpty {
                        Text(pos)
                            .font(.system(size: 12, weight: .medium, design: .rounded))
                            .foregroundStyle(palette.sub)
                    }
                    if let via = result.matchedVia {
                        Text(via)
                            .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                            .foregroundStyle(palette.accent)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(palette.accent.opacity(0.14), in: Capsule())
                    }
                } else {
                    Text(selection.normalized)
                        .font(.system(size: 15.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(palette.ink)
                }

                Spacer(minLength: 8)

                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(palette.sub)
                        .frame(width: 26, height: 26)
                        .background(palette.s2, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close lookup")
            }

            if let result = selection.result {
                if let pronunciation = pronunciationLine(for: result.entry) {
                    Text(pronunciation)
                        .font(.system(size: 12.5, weight: .medium, design: .rounded))
                        .foregroundStyle(palette.accent)
                }
                if let gloss = result.entry.gloss, !gloss.isEmpty {
                    Text(gloss)
                        .font(.system(size: 13.5, weight: .medium, design: .rounded))
                        .lineSpacing(3)
                        .foregroundStyle(palette.ink.opacity(0.88))
                }
                if let note = result.entry.note, !note.isEmpty {
                    Text(note)
                        .font(.system(size: 12, weight: .regular, design: .rounded))
                        .lineSpacing(2)
                        .foregroundStyle(palette.sub)
                }
            } else if lexiconLoaded {
                Text("Not found in the imported offline lexicon.")
                    .font(.system(size: 13, weight: .medium, design: .rounded))
                    .foregroundStyle(palette.sub)
            } else {
                HStack(alignment: .center, spacing: 10) {
                    Text("Import an offline lexicon file to look up words.")
                        .font(.system(size: 13, weight: .medium, design: .rounded))
                        .foregroundStyle(palette.sub)
                    Spacer(minLength: 4)
                    Button("Import…", action: onImportLexicon)
                        .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(palette.accent)
                        .buttonStyle(.plain)
                }
            }
        }
        .padding(.horizontal, 15)
        .padding(.vertical, 12)
        .background(palette.s1, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(palette.hairline, lineWidth: 1)
        )
    }

    private func pronunciationLine(for entry: LexiconEntry) -> String? {
        var parts: [String] = []
        if let stress = entry.stress, !stress.isEmpty { parts.append(stress) }
        if let ipa = entry.ipa, !ipa.isEmpty {
            let formatted = ipa.hasPrefix("/") ? ipa : "/\(ipa)/"
            parts.append(formatted)
        }
        return parts.isEmpty ? nil : parts.joined(separator: "  ·  ")
    }
}

// MARK: - Editorial Transcript Sheet (Bubble-Free + Tap-Word Lookup + Replay)

private struct StrataTranscriptSheet: View {
    let check: ModelCheck
    let onImportLexicon: () -> Void
    @State private var selection: WordSelection?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dismiss) private var dismiss

    private var palette: StrataPalette { StrataPalette(scheme: scheme) }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 22) {
                            ForEach(check.messages) { message in
                                VStack(alignment: .leading, spacing: 6) {
                                    HStack {
                                        Text(message.fromLearner
                                             ? (check.profiles.current?.displayName ?? "You")
                                             : (check.partnerName ?? "Partner"))
                                            .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                                            .foregroundStyle(palette.sub)
                                        Spacer()
                                        if !message.fromLearner && !message.failed && check.voiceLoaded && !message.text.isEmpty {
                                            Button {
                                                check.say(message.text)
                                            } label: {
                                                Image(systemName: "speaker.wave.2")
                                                    .font(.system(size: 12.5, weight: .medium))
                                                    .foregroundStyle(palette.sub)
                                            }
                                            .buttonStyle(.plain)
                                            .accessibilityLabel("Replay reply")
                                        }
                                    }

                                    let bodyText = message.text.isEmpty ? "…" : message.text + (message.cutOff ? " —" : "")
                                    if message.failed {
                                        Text(bodyText)
                                            .font(.system(size: 18, weight: .medium, design: .rounded))
                                            .foregroundStyle(palette.live)
                                    } else {
                                        TappableUtteranceView(
                                            text: bodyText,
                                            messageKey: "tr-\(message.id.uuidString)",
                                            lexicon: check.lexicon,
                                            selectedTokenID: selection?.tokenID,
                                            palette: palette,
                                            accent: palette.accent,
                                            fontSize: 18.5,
                                            onTapWord: { tokenID, rawWord, nextWord in
                                                let norm = LookupStore.normalize(rawWord)
                                                guard !norm.isEmpty else { return }
                                                UISelectionFeedbackGenerator().selectionChanged()
                                                if selection?.tokenID == tokenID {
                                                    withAnimation(.easeOut(duration: 0.16)) { selection = nil }
                                                } else {
                                                    withAnimation(.easeOut(duration: 0.18)) {
                                                        selection = WordSelection(
                                                            tokenID: tokenID,
                                                            displayWord: rawWord,
                                                            normalized: norm,
                                                            result: check.lexicon.lookup(rawWord, nextWord: nextWord)
                                                        )
                                                    }
                                                }
                                            }
                                        )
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

                if let selection {
                    LookupPeekCard(
                        selection: selection,
                        lexiconLoaded: check.lexicon.isLoaded,
                        palette: palette,
                        onImportLexicon: onImportLexicon,
                        onDismiss: { withAnimation(.easeOut(duration: 0.16)) { self.selection = nil } }
                    )
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                }
            }
            .background(palette.s2.ignoresSafeArea())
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

private struct StrataPartnerSheet: View {
    @Bindable var check: ModelCheck
    let onImportJSON: () -> Void
    let onOpenLab: () -> Void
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
                    Picker("Microphone", selection: $check.talkMode) {
                        ForEach(ModelCheck.TalkMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    Toggle("Short spoken replies", isOn: $check.conciseReplies)
                }

                Section("Offline lookup") {
                    if check.lexicon.isLoaded {
                        LabeledContent(
                            check.lexicon.lexiconName ?? "Lexicon",
                            value: "\(check.lexicon.entryCount) entries"
                        )
                    } else {
                        Text("No lexicon imported yet.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    Button("Import personas or lexicon…", action: onImportJSON)
                }

                Section {
                    Button("Models, speech tuning and diagnostics (Lab)", action: onOpenLab)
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
            .onChange(of: check.talkMode) { check.saveSettings() }
            .onChange(of: check.conciseReplies) { check.saveSettings() }
        }
    }
}
