import Foundation
import Observation
import UIKit

/// The phone check: loads a model, measures memory and speed, and holds a conversation,
/// typed or spoken, with replies read aloud.
@MainActor
@Observable
final class ModelCheck {
    enum TalkMode: String, CaseIterable, Identifiable {
        /// Hold the microphone while speaking.
        case hold
        /// Tap once; Lite sends when the learner pauses.
        case pause

        var id: String { rawValue }
        var title: String { self == .hold ? "Hold to talk" : "Tap, then pause to send" }
    }

    struct Heard {
        var audioSeconds: Double
        var milliseconds: Double
        var speechSeconds: Double
    }

    struct Message: Identifiable {
        let id = UUID()
        var fromLearner: Bool
        var text: String
        var stats: ReplyStats?
        var failed = false
        /// For something the learner said aloud: how long it was and how long the recogniser took.
        var heard: Heard?
        /// For a reply: from the end of the learner's speech (or from sending) to the first sound.
        var firstSoundMilliseconds: Double?
        var firstSoundAfterSpeech = false
        /// The learner spoke before the reply was finished.
        var cutOff = false
    }

    struct Spoken {
        var sentences = 0
        var audioSeconds = 0.0
        var synthesisMilliseconds = 0.0
        var firstSoundMilliseconds: Double?
        var afterSpeech = false
    }

    /// Who the partner is, when no persona is chosen.
    static let anyone = "You are having a relaxed conversation in Malagasy."
    /// Who they are talking with, when no profile is chosen.
    static let someone = "The person you are talking with is learning Malagasy."

    /// Asks the partner, at the end of a conversation, for a note to remember it by.
    static func noteRequest(person: String) -> String {
        "(This message is from the app, not from \(person). The conversation is over. In English and in at most "
            + "three short sentences, note what you learned about \(person) and what you talked about, so that you "
            + "remember it next time. Write only the note.)"
    }
    /// How the partner talks, whoever they are: the conversation mode's manner.
    static let rules = """
        Speak natural, everyday Malagasy, as one person talking with another. \
        Reply in one or two short sentences. If you are not sure what they mean, ask. \
        Do not correct their mistakes unless they ask you to. \
        You are not an assistant: do not offer help or services, and never ask how you can help.
        """

    let engine = LlamaEngine()
    let personas = PersonaStore()
    let profiles = ProfileStore()
    let lexicon = LookupStore()
    var useGPU = true
    private(set) var loadedFile: String?
    private(set) var loadedSHA256: String?
    private(set) var loadReport: LoadReport?
    private(set) var bench: BenchReport?
    private(set) var lastReply: ReplyStats?
    private(set) var activity: String?
    private(set) var replying = false
    private(set) var transcribing = false
    private(set) var error: String?
    private(set) var footprint: UInt64 = 0
    private(set) var available: UInt64 = 0
    private(set) var peakFootprint: UInt64 = 0
    private(set) var messages: [Message] = []

    /// Footprint plus available memory when the app started: the most it may use.
    let limitAtLaunch: UInt64
    /// What was running when the app last closed unexpectedly, if anything.
    let interrupted: String?

    private let marker: URL
    private let defaults = UserDefaults.standard

    // MARK: Settings

    /// The chosen persona's id; nil for no persona.
    var personaID: String?
    /// 0 for a woman, 1 for a man: the partner's name and voice.
    var voiceIndex: Int
    var speakReplies: Bool
    /// The voice's speed input; 1.0 is slower than everyday speech.
    var voiceSpeed: Double
    var talkMode: TalkMode
    /// In the pause mode: how long a pause ends the learner's turn.
    var pauseSeconds: Double
    /// In the pause mode: listen again when the reply has been spoken.
    var keepListening: Bool
    /// Put what was heard in the text field to correct, instead of sending it.
    var reviewBeforeSending: Bool
    /// In the pause mode: keep the microphone on beside the voice, with echo cancellation, so that the
    /// learner can talk over the partner.
    var talkOverVoice: Bool
    /// Optional shorter spoken replies (~2 sentences); off by default so replies sound natural.
    var conciseReplies: Bool
    /// Set once the app has attempted its initial auto-load of already-downloaded models.
    private var didAutoLoad = false

    // MARK: Speech state

    let recogniser = Recogniser()
    let voice = Voice()
    let audio = AudioIO()
    private(set) var recogniserLoaded = false
    private(set) var voiceLoaded = false
    private(set) var recogniserLoadMilliseconds: Double?
    private(set) var voiceLoadMilliseconds: Double?
    private(set) var footprintAfterSpeechLoad: UInt64?
    private(set) var speechActivity: String?
    private(set) var speechError: String?
    private(set) var listening = false
    private(set) var listeningStarted: Date?
    private(set) var lastHeard: Heard?
    private(set) var lastSpoken: Spoken?
    /// What was heard, waiting in the text field for the learner to check.
    var heardDraft: String?
    /// Set while the Talk screen is open, so that Lite only listens again there.
    var talkVisible = false
    private var wantsToListen = false
    private var splitter = SentenceSplitter()
    private var sentences: AsyncStream<String>.Continuation?
    private var speaking: Task<Void, Never>?
    private var watcher: Task<Void, Never>?
    private var listenAgain: Task<Void, Never>?
    /// The instructions the current conversation was held with.
    private var promptInUse: String?
    /// When the partner last fell quiet, for the pause mode's time limit.
    private var quietSince = Date.now
    /// Set when the learner spoke over the voice, while their turn goes on.
    private var bargedIn = false
    /// Times the learner spoke over the voice, and how many of those turns were empty when written down.
    private(set) var bargeIns = 0
    private(set) var emptyBargeIns = 0
    /// Set while the model writes a note to remember the last conversation by.
    private(set) var remembering = false
    /// The last note: how long it took and how long it was.
    private(set) var lastNote: (milliseconds: Double, characters: Int)?

    init() {
        limitAtLaunch = DeviceMemory.footprint() + DeviceMemory.available()
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        let marker = support.appendingPathComponent("running.txt")
        self.marker = marker
        interrupted = try? String(contentsOf: marker, encoding: .utf8)
        try? FileManager.default.removeItem(at: marker)
        let saved = UserDefaults.standard
        personaID = saved.string(forKey: "partner.persona")
        voiceIndex = min(max(saved.integer(forKey: "speech.voice"), 0), Voice.names.count - 1)
        speakReplies = saved.object(forKey: "speech.speakReplies") as? Bool ?? true
        var speed = saved.object(forKey: "speech.speed") as? Double ?? 1.8
        if !saved.bool(forKey: "speech.speedMigratedV5") {
            if abs(speed - 1.5) < 0.01 { speed = 1.8 }
            saved.set(speed, forKey: "speech.speed")
            saved.set(true, forKey: "speech.speedMigratedV5")
        }
        voiceSpeed = speed
        talkMode = TalkMode(rawValue: saved.string(forKey: "speech.mode") ?? "") ?? .pause
        pauseSeconds = saved.object(forKey: "speech.pause") as? Double ?? 1.2
        keepListening = saved.object(forKey: "speech.keepListening") as? Bool ?? true
        reviewBeforeSending = saved.object(forKey: "speech.review") as? Bool ?? false
        talkOverVoice = saved.object(forKey: "speech.talkOver") as? Bool ?? true
        var concise = saved.object(forKey: "chat.concise") as? Bool ?? false
        if !saved.bool(forKey: "chat.conciseMigratedV6") {
            concise = false
            saved.set(false, forKey: "chat.concise")
            saved.set(true, forKey: "chat.conciseMigratedV6")
        }
        conciseReplies = concise
        refreshMemory()
        audio.onInterruption = { [weak self] in self?.pauseTalk() }
    }

    var isLoaded: Bool { loadedFile != nil }
    var busy: Bool { activity != nil || replying || transcribing || remembering }

    var persona: Persona? { personas.persona(id: personaID) }
    var partnerName: String? { persona?.name(gender: voiceIndex) }

    /// The persona id that memories are kept under.
    var partnerKey: String { persona?.id ?? "none" }

    /// Echo cancellation is used in the pause mode, when the learner may talk over the partner.
    var usesDuplex: Bool { talkMode == .pause && talkOverVoice }

    /// The instructions for the model: who the partner is, who they are talking with and what they
    /// remember of them, then how they talk.
    var systemPrompt: String {
        let partner = persona?.instructions(gender: voiceIndex) ?? Self.anyone
        let person = profiles.current?.description(partner: partnerKey) ?? Self.someone
        return partner + "\n\n" + person + "\n\n" + Self.rules
    }

    func saveSettings() {
        defaults.set(personaID, forKey: "partner.persona")
        defaults.set(voiceIndex, forKey: "speech.voice")
        defaults.set(speakReplies, forKey: "speech.speakReplies")
        defaults.set(voiceSpeed, forKey: "speech.speed")
        defaults.set(talkMode.rawValue, forKey: "speech.mode")
        defaults.set(pauseSeconds, forKey: "speech.pause")
        defaults.set(keepListening, forKey: "speech.keepListening")
        defaults.set(reviewBeforeSending, forKey: "speech.review")
        defaults.set(talkOverVoice, forKey: "speech.talkOver")
        defaults.set(conciseReplies, forKey: "chat.concise")
        if !usesDuplex && audio.isDuplex {
            cancelListening()
            audio.stopDuplex()
        }
    }

    /// A different partner means a new conversation.
    func partnerChanged() {
        saveSettings()
        if let promptInUse, promptInUse != systemPrompt { newConversation() }
    }

    func refreshMemory() {
        footprint = DeviceMemory.footprint()
        available = DeviceMemory.available()
        peakFootprint = max(peakFootprint, footprint)
    }

    /// Written before each step and removed after it, so that a step iOS ends is reported next time.
    private func mark(_ step: String?) {
        if let step {
            try? step.write(to: marker, atomically: true, encoding: .utf8)
        } else {
            try? FileManager.default.removeItem(at: marker)
        }
    }

    /// Automatically loads already-downloaded language and speech models on first appearance,
    /// unless the previous run was terminated unexpectedly by iOS (to prevent launch crash loops).
    func autoLoadIfReady(store: ModelStore) async {
        guard !didAutoLoad else { return }
        didAutoLoad = true
        guard interrupted == nil else { return }
        if !isLoaded, !busy, let ready = store.languageItems.first(where: { $0.state == .ready }) {
            await load(fileName: ready.fileName, url: store.url(for: ready.fileName), sha256: store.sha256(for: ready.fileName))
        }
        await loadSpeech(
            recogniserFile: store.isReady(ModelCatalog.recogniser) ? store.url(for: ModelCatalog.recogniser.fileName) : nil,
            voiceFile: store.isReady(ModelCatalog.voice) ? store.url(for: ModelCatalog.voice.fileName) : nil)
    }

    /// Routes an imported `.json` file to either Personas or Offline Lexicon based on its `schema` field.
    @discardableResult
    func importJSON(from url: URL) -> String? {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let schema: String?
        do {
            struct Header: Decodable { let schema: String }
            let data = try Data(contentsOf: url)
            schema = try JSONDecoder().decode(Header.self, from: data).schema
        } catch {
            return "Could not read JSON file: \(error.localizedDescription)"
        }
        switch schema {
        case PersonaFile.schema:
            personas.importFile(from: url)
            return personas.error
        case LexiconFile.schema:
            lexicon.importFile(from: url)
            return lexicon.error
        default:
            return "Unrecognised JSON schema \"\(schema ?? "none")\". Expected \(PersonaFile.schema) or \(LexiconFile.schema)."
        }
    }

    // MARK: The language model

    func load(fileName: String, url: URL, sha256: String?) async {
        guard !busy else { return }
        activity = "Loading"
        error = nil
        bench = nil
        lastReply = nil
        messages = []
        loadedFile = nil
        mark("Loading \(fileName) (GPU \(useGPU ? "on" : "off"))")
        do {
            loadReport = try await engine.load(path: url.path(percentEncoded: false), gpu: useGPU)
            loadedFile = fileName
            loadedSHA256 = sha256
        } catch {
            loadReport = nil
            self.error = error.localizedDescription
        }
        mark(nil)
        activity = nil
        refreshMemory()
        // A conversation the app closed on is noted now, before the next one begins.
        if isLoaded, let pending = profiles.pending {
            remembering = true
            Task { await self.remember(pending) }
        }
    }

    func unload() async {
        guard !busy, !remembering else { return }
        cancelListening()
        stopSpeaking()
        audio.stopDuplex()
        await engine.unload()
        loadedFile = nil
        loadedSHA256 = nil
        loadReport = nil
        bench = nil
        lastReply = nil
        messages = []
        refreshMemory()
    }

    func runBench() async {
        guard isLoaded, !busy else { return }
        activity = "Running the speed test"
        error = nil
        mark("Speed test on \(loadedFile ?? "?")")
        do {
            bench = try await engine.bench()
        } catch {
            self.error = error.localizedDescription
        }
        mark(nil)
        activity = nil
        refreshMemory()
    }

    // MARK: Conversation

    /// Sends a turn. `heard` and `since` are set when the learner spoke it: then the time to the
    /// first sound is measured from the end of their speech.
    func send(_ text: String, heard: Heard? = nil, since: ContinuousClock.Instant? = nil) async {
        let said = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // The note on the last conversation is written first, so that this conversation remembers it.
        while remembering { try? await Task.sleep(for: .milliseconds(50)) }
        guard !said.isEmpty, isLoaded, !busy else { return }
        let started = since ?? ContinuousClock.now
        replying = true
        speechError = nil
        stopSpeaking()
        messages.append(Message(fromLearner: true, text: said, heard: heard))
        let turns = conversationTurns
        messages.append(Message(fromLearner: false, text: ""))
        let index = messages.count - 1
        let voiced = speakReplies && voiceLoaded
        if voiced { beginSpeaking(replyID: messages[index].id, since: started, afterSpeech: heard != nil) }
        mark("Conversation on \(loadedFile ?? "?")")
        let instructions = systemPrompt
        promptInUse = instructions
        // With echo cancellation, listen for the next turn at once: the learner may talk over the reply.
        if usesDuplex && keepListening && talkVisible && audio.isDuplex {
            Task { await self.startListening(interrupt: false) }
        }
        let tokenCap = conciseReplies ? 112 : 192
        let sentenceCap: Int? = conciseReplies ? 2 : nil
        for await event in engine.reply(system: instructions, turns: turns, maxTokens: tokenCap, maxSentences: sentenceCap) {
            switch event {
            case .text(let reply):
                messages[index].text = reply
                if voiced { queue(splitter.take(from: reply, final: false)) }
            case .finished(let stats):
                messages[index].stats = stats
                messages[index].cutOff = stats.stopped
                lastReply = stats
            case .failed(let reason):
                messages[index].text = reason
                messages[index].failed = true
            }
        }
        if voiced {
            if !messages[index].failed && !messages[index].cutOff {
                queue(splitter.take(from: messages[index].text, final: true))
            }
            sentences?.finish()
            sentences = nil
        }
        mark(nil)
        replying = false
        refreshMemory()
        if let profile = profiles.currentID, !messages[index].failed {
            profiles.pending = PendingConversation(profile: profile, partner: partnerKey, gender: voiceIndex,
                                                   system: instructions, turns: conversationTurns)
        }
        if !messages[index].failed && !messages[index].cutOff { listenAgainWhenQuiet() }
    }

    /// The conversation as the model holds it: failed replies are left out.
    private var conversationTurns: [ChatTurn] {
        messages.filter { !$0.failed }.map { ChatTurn(fromLearner: $0.fromLearner, text: $0.text) }
    }

    /// Ends the conversation. With a profile chosen, the partner first notes what to remember of it.
    func newConversation() {
        guard !replying, !transcribing, activity == nil else { return }
        cancelListening()
        stopSpeaking()
        messages = []
        promptInUse = nil
        if isLoaded, !remembering, let pending = profiles.pending {
            remembering = true
            Task { await self.remember(pending) }
        }
    }

    /// Asks the partner for a note on a conversation and keeps it in the person's profile. The request
    /// continues the conversation as the model holds it, so that only the request itself is read.
    private func remember(_ conversation: PendingConversation) async {
        remembering = true
        defer {
            remembering = false
            refreshMemory()
        }
        guard isLoaded, let profile = profiles.profile(id: conversation.profile),
              conversation.turns.filter(\.fromLearner).count >= 2 else {
            profiles.pending = nil
            return
        }
        let person = profile.trimmedName.isEmpty ? "the person you were talking with" : profile.trimmedName
        let request = ChatTurn(fromLearner: true, text: Self.noteRequest(person: person))
        mark("Noting the conversation on \(loadedFile ?? "?")")
        let clock = ContinuousClock()
        let start = clock.now
        var note = ""
        var failed = false
        for await event in engine.reply(system: conversation.system, turns: conversation.turns + [request],
                                        maxTokens: 256, maxSentences: nil) {
            switch event {
            case .text(let text): note = text
            case .finished: break
            case .failed: failed = true
            }
        }
        mark(nil)
        note = note.trimmingCharacters(in: .whitespacesAndNewlines)
        if !failed, !note.isEmpty {
            profiles.remember(String(note.prefix(600)), partner: conversation.partner,
                              gender: conversation.gender ?? voiceIndex, for: profile.id)
            lastNote = ((clock.now - start).milliseconds, note.count)
        }
        profiles.pending = nil
    }

    // MARK: Speech

    func loadSpeech(recogniserFile: URL?, voiceFile: URL?) async {
        guard speechActivity == nil else { return }
        if let voiceFile, !voiceLoaded {
            speechActivity = "Getting the voice ready"
            mark("Loading the voice")
            do {
                voiceLoadMilliseconds = try await voice.load(path: voiceFile.path(percentEncoded: false))
                voiceLoaded = true
            } catch {
                speechError = error.localizedDescription
            }
            mark(nil)
        }
        if let recogniserFile, !recogniserLoaded {
            speechActivity = "Getting the speech recogniser ready"
            mark("Loading the speech recogniser")
            do {
                recogniserLoadMilliseconds = try await recogniser.load(path: recogniserFile.path(percentEncoded: false))
                recogniserLoaded = true
            } catch {
                speechError = error.localizedDescription
            }
            mark(nil)
        }
        speechActivity = nil
        refreshMemory()
        if voiceLoaded || recogniserLoaded { footprintAfterSpeechLoad = footprint }
    }

    func unloadSpeech() async {
        cancelListening()
        stopSpeaking()
        audio.stopDuplex()
        await voice.unload()
        await recogniser.unload()
        voiceLoaded = false
        recogniserLoaded = false
        footprintAfterSpeechLoad = nil
        refreshMemory()
    }

    /// The learner may start speaking at any time, even while the partner is talking or writing.
    var canListen: Bool { recogniserLoaded && isLoaded && activity == nil && !transcribing && !remembering }

    /// The partner is writing or saying a reply.
    var partnerTalking: Bool { replying || audio.isSpeaking }

    /// The learner may talk over the partner now: the microphone is on beside the voice.
    var listeningOverPartner: Bool { listening && audio.isDuplex && partnerTalking && !bargedIn }

    /// Starts the microphone. With `interrupt`, it stops the voice, and the reply if one is being written;
    /// without, it listens beside them through echo cancellation.
    func startListening(interrupt: Bool = true) async {
        guard canListen, !listening, !wantsToListen else { return }
        listenAgain?.cancel()
        listenAgain = nil
        wantsToListen = true
        speechError = nil
        bargedIn = false
        quietSince = .now
        if interrupt { interruptPartner() }
        do {
            if usesDuplex && !audio.isDuplex {
                try await audio.startDuplex()
            } else if !usesDuplex && audio.isDuplex {
                audio.stopDuplex()
            }
            try await audio.startListening()
        } catch {
            wantsToListen = false
            speechError = error.localizedDescription
            return
        }
        guard wantsToListen else {
            // Released or cancelled while the microphone was starting.
            audio.cancelListening()
            return
        }
        listening = true
        listeningStarted = .now
        if talkMode == .pause && interrupt { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
        watchListening()
    }

    /// Stops the voice, and the reply if one is being written.
    private func interruptPartner() {
        if audio.isSpeaking, !replying, let last = messages.indices.last,
           !messages[last].fromLearner, !messages[last].failed {
            messages[last].cutOff = true
        }
        stopSpeaking()
        if replying { engine.stopReply() }
    }

    /// The microphone button in the pause mode: starts listening; while the partner talks over an open
    /// microphone, cuts in; otherwise sends what was said at once.
    func microphoneTapped() async {
        guard listening else {
            await startListening()
            return
        }
        if listeningOverPartner {
            bargedIn = true
            interruptPartner()
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        } else {
            await stopListening()
        }
    }

    /// Ends a turn at the 30-second limit, and in the pause mode when the learner pauses after speaking.
    /// With echo cancellation, steady speech while the partner talks cuts in, and no turn ends until then.
    private func watchListening() {
        watcher?.cancel()
        watcher = Task { [weak self] in
            var voiceWasPlaying = false
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                guard let self, self.listening, !Task.isCancelled, let started = self.listeningStarted else { return }
                var heard = self.audio.capture.current
                if self.audio.isDuplex {
                    let voicePlaying = self.audio.isSpeaking
                    // What is left of the voice after echo cancellation must not pass for the learner.
                    self.audio.capture.strict = voicePlaying
                    if self.partnerTalking { self.quietSince = .now }
                    if self.partnerTalking && !self.bargedIn {
                        voiceWasPlaying = voiceWasPlaying || voicePlaying
                        if heard.recentSpeechSeconds >= 0.3 {
                            self.bargedIn = true
                            self.bargeIns += 1
                            self.interruptPartner()
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        } else if heard.bufferedSeconds >= 10 {
                            // Only stray moments of the voice were heard; start the recording afresh.
                            self.audio.capture.restart()
                        }
                        continue
                    }
                    if voiceWasPlaying && !self.bargedIn {
                        voiceWasPlaying = false
                        // The voice ended on its own: forget what was heard under it, unless the learner
                        // has just begun to speak.
                        if heard.recentSpeechSeconds < 0.1 {
                            self.audio.capture.restart()
                            heard = self.audio.capture.current
                        }
                    }
                }
                // stopListening cancels this watcher, and a cancelled task would cut the reply short,
                // so the turn ends in a task of its own.
                if heard.bufferedSeconds >= Recogniser.longest - 0.5 {
                    Task { await self.stopListening() }
                    return
                }
                guard self.talkMode == .pause else { continue }
                if heard.speechSeconds >= 0.25 && heard.silenceSeconds >= self.pauseSeconds {
                    Task { await self.stopListening() }
                    return
                }
                let waited = Date.now.timeIntervalSince(max(started, self.quietSince))
                if heard.speechSeconds < 0.25 && waited >= 8 {
                    self.cancelListening()
                    // The microphone goes off until the learner taps it again.
                    self.audio.stopDuplex()
                    self.speechError = "Nothing was heard, so Lite stopped listening. Tap the microphone to talk."
                    return
                }
            }
        }
    }

    /// Stops the microphone, writes down what was heard and sends it (or leaves it to be checked).
    func stopListening() async {
        wantsToListen = false
        guard listening else { return }
        watcher?.cancel()
        watcher = nil
        listening = false
        listeningStarted = nil
        let stopped = ContinuousClock.now
        let speechSeconds = audio.capture.current.speechSeconds
        let captured = audio.stopListening()
        audio.capture.strict = false
        let cutIn = bargedIn
        bargedIn = false
        // The wait for the reply counts from the end of the speech, not from the release or the pause.
        let speechEnded = stopped - .seconds(captured.trailingSilence)
        let seconds = Double(captured.samples.count) / Recogniser.sampleRate
        guard seconds >= 0.3, captured.hasSpeech || talkMode == .hold else {
            if cutIn {
                emptyBargeIns += 1
                listenAgainWhenQuiet()
            }
            speechError = talkMode == .hold
                ? "That was too short to hear. Hold the microphone while you speak."
                : "Nothing clear was heard. Tap the microphone and speak."
            return
        }
        if !captured.hasSpeech {
            speechError = "Nothing clear was heard. Hold the microphone closer while speaking."
            return
        }
        transcribing = true
        speechActivity = "Writing down what you said"
        mark("Recognising speech")
        let clock = ContinuousClock()
        let start = clock.now
        var said = ""
        var heard: Heard?
        do {
            said = try await recogniser.transcribe(captured.samples)
            heard = Heard(audioSeconds: seconds, milliseconds: (clock.now - start).milliseconds, speechSeconds: speechSeconds)
            lastHeard = heard
        } catch {
            speechError = error.localizedDescription
        }
        mark(nil)
        speechActivity = nil
        transcribing = false
        refreshMemory()
        guard let heard else { return }
        guard !said.isEmpty else {
            if cutIn {
                // Probably the voice itself was taken for speech: listen on.
                emptyBargeIns += 1
                listenAgainWhenQuiet()
            }
            speechError = "Nothing was heard. Try again, a little closer to the phone."
            return
        }
        // A reply that the learner interrupted finishes its last token first.
        while replying {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(20))
        }
        if reviewBeforeSending {
            heardDraft = said
            return
        }
        await send(said, heard: heard, since: speechEnded)
    }

    /// Stops the microphone and forgets what it heard.
    func cancelListening() {
        wantsToListen = false
        watcher?.cancel()
        watcher = nil
        bargedIn = false
        audio.capture.strict = false
        guard listening else { return }
        listening = false
        listeningStarted = nil
        audio.cancelListening()
    }

    /// Leaving the Talk screen, or the app, stops the microphone and the voice.
    func leaveTalk() {
        talkVisible = false
        pauseTalk()
    }

    /// The app is no longer in front: the microphone goes off and the voice stops.
    func pauseTalk() {
        listenAgain?.cancel()
        listenAgain = nil
        cancelListening()
        stopSpeaking()
        audio.stopDuplex()
    }

    /// In the pause mode with "listen again" on: once the reply has been heard, listen for the next turn.
    private func listenAgainWhenQuiet() {
        guard talkMode == .pause, keepListening, talkVisible, recogniserLoaded else { return }
        listenAgain?.cancel()
        listenAgain = Task { [weak self] in
            if let speaking = self?.speaking { await speaking.value }
            while self?.audio.isSpeaking == true {
                if Task.isCancelled { return }
                try? await Task.sleep(for: .milliseconds(50))
            }
            // A moment's gap, so that the microphone does not catch the end of the voice.
            try? await Task.sleep(for: .milliseconds(300))
            guard let self, !Task.isCancelled, self.talkMode == .pause, self.keepListening, self.talkVisible,
                  !self.listening, !self.busy, self.heardDraft == nil else { return }
            self.listenAgain = nil
            await self.startListening()
        }
    }

    /// Reads a reply aloud again.
    func say(_ text: String) {
        guard voiceLoaded, !listening || audio.isDuplex else { return }
        stopSpeaking()
        beginSpeaking(replyID: nil, since: ContinuousClock.now, afterSpeech: false)
        queue(splitter.take(from: text, final: true))
        sentences?.finish()
        sentences = nil
    }

    func stopSpeaking() {
        speaking?.cancel()
        speaking = nil
        sentences?.finish()
        sentences = nil
        audio.stopSpeaking()
    }

    private func queue(_ pieces: [String]) {
        for piece in pieces { sentences?.yield(piece) }
    }

    /// Starts a queue that turns each sentence into audio and plays it after the one before.
    private func beginSpeaking(replyID: UUID?, since: ContinuousClock.Instant, afterSpeech: Bool) {
        splitter.reset()
        let (stream, continuation) = AsyncStream.makeStream(of: String.self)
        sentences = continuation
        let chosenVoice = voiceIndex
        let speed = Float(voiceSpeed)
        speaking = Task { [weak self] in
            var spoken = Spoken(afterSpeech: afterSpeech)
            for await sentence in stream {
                guard let self, !Task.isCancelled else { break }
                let clock = ContinuousClock()
                let start = clock.now
                do {
                    guard let samples = try await self.voice.speak(sentence, voice: chosenVoice, speed: speed) else { continue }
                    if Task.isCancelled { break }
                    spoken.synthesisMilliseconds += (clock.now - start).milliseconds
                    spoken.sentences += 1
                    spoken.audioSeconds += Double(samples.count) / Voice.sampleRate
                    try self.audio.play(samples)
                    if spoken.firstSoundMilliseconds == nil {
                        let waited = (clock.now - since).milliseconds
                        spoken.firstSoundMilliseconds = waited
                        if let replyID, let index = self.messages.firstIndex(where: { $0.id == replyID }) {
                            self.messages[index].firstSoundMilliseconds = waited
                            self.messages[index].firstSoundAfterSpeech = afterSpeech
                        }
                    }
                    self.lastSpoken = spoken
                    self.refreshMemory()
                } catch {
                    self.speechError = error.localizedDescription
                }
            }
        }
    }

    // MARK: Results

    func resultsJSON() -> String {
        let bundle = Bundle.main.infoDictionary ?? [:]
        var results: [String: Any] = [
            "schema": "faloo-lite-voice-v3",
            "app": "\(bundle["CFBundleShortVersionString"] ?? "?") (\(bundle["CFBundleVersion"] ?? "?"))",
            "device": DeviceMemory.machine,
            "ios": UIDevice.current.systemVersion,
            "physical_memory": DeviceMemory.physical,
            "limit_at_launch": limitAtLaunch,
            "footprint_now": footprint,
            "available_now": available,
            "peak_footprint_seen": peakFootprint,
        ]
        if let interrupted { results["closed_unexpectedly_during"] = interrupted }
        if let error { results["error"] = error }
        if let file = loadedFile, let report = loadReport {
            results["model"] = [
                "file": file,
                "sha256": loadedSHA256 ?? "",
                "description": report.description,
                "bytes": report.fileBytes,
                "parameters": report.parameters,
                "gpu": report.gpu,
                "load_ms": rounded(report.milliseconds),
                "footprint_before": report.footprintBefore,
                "footprint_after": report.footprintAfter,
                "available_after": report.availableAfter,
                "thinking_template": report.thinkingTemplate,
                "system_info": report.systemInfo,
            ] as [String: Any]
        }
        if let bench {
            results["speed_test"] = [
                "prompt_tokens": bench.promptTokens,
                "prefill_ms": rounded(bench.prefillMilliseconds),
                "prefill_tokens_per_s": rounded(bench.prefillPerSecond),
                "first_token_ms": rounded(bench.firstTokenMilliseconds),
                "generated_tokens": bench.generatedTokens,
                "generation_ms": rounded(bench.generationMilliseconds),
                "generation_tokens_per_s": rounded(bench.generationPerSecond),
                "peak_footprint": bench.peakFootprint,
                "lowest_available": bench.minimumAvailable,
            ] as [String: Any]
        }
        var partner: [String: Any] = [
            "persona": persona?.id ?? "none",
            "gender": voiceIndex == 1 ? "man" : "woman",
            "personas_imported": personas.personas.count,
        ]
        if let partnerName { partner["name"] = partnerName }
        results["partner"] = partner
        // Counts only: names, interests and memories stay on the phone.
        var person: [String: Any] = [
            "profiles": profiles.profiles.count,
            "profile_chosen": profiles.current != nil,
            "conversation_waiting_to_be_noted": profiles.pending != nil,
        ]
        if let current = profiles.current {
            person["native_speaker"] = current.native
            person["memories_with_this_partner"] = current.memories.filter { $0.partner == partnerKey }.count
            person["memories_in_prompt"] = min(current.memories.filter { $0.partner == partnerKey }.count,
                                               ProfileStore.recalled)
        }
        if let lastNote {
            person["last_note_ms"] = rounded(lastNote.milliseconds)
            person["last_note_characters"] = lastNote.characters
        }
        results["person"] = person
        let replies = messages.filter { !$0.fromLearner }
        results["conversation"] = [
            "turns": messages.count,
            "concise_replies": conciseReplies,
            "talk_style": "strata",
            "lexicon_entries": lexicon.entryCount,
            "replies_cut_off": replies.filter(\.cutOff).count,
            "first_token_ms": replies.compactMap { $0.stats.map { rounded($0.firstTokenMilliseconds) } },
            "reused_tokens": replies.compactMap { $0.stats?.reusedTokens },
            "first_sound_ms": replies.compactMap { $0.firstSoundMilliseconds.map { rounded($0) } },
        ] as [String: Any]
        if let lastReply {
            results["last_reply"] = [
                "prompt_tokens": lastReply.promptTokens,
                "reused_tokens": lastReply.reusedTokens,
                "first_token_ms": rounded(lastReply.firstTokenMilliseconds),
                "generated_tokens": lastReply.generatedTokens,
                "tokens_per_s": rounded(lastReply.tokensPerSecond),
                "stopped": lastReply.stopped,
            ] as [String: Any]
        }
        var speech: [String: Any] = [
            "recogniser_loaded": recogniserLoaded,
            "voice_loaded": voiceLoaded,
            "voice": Voice.names[voiceIndex],
            "speed": rounded(voiceSpeed),
            "speak_replies": speakReplies,
            "talk_mode": talkMode.rawValue,
            "pause_s": rounded(pauseSeconds),
            "keep_listening": keepListening,
            "review_before_sending": reviewBeforeSending,
            "talk_over_voice": talkOverVoice,
            "echo_cancellation_used": usesDuplex,
            "cut_ins_by_voice": bargeIns,
            "cut_ins_with_nothing_heard": emptyBargeIns,
            "turns_spoken_by_learner": messages.filter { $0.heard != nil }.count,
        ]
        if let value = recogniserLoadMilliseconds { speech["recogniser_load_ms"] = rounded(value) }
        if let value = voiceLoadMilliseconds { speech["voice_load_ms"] = rounded(value) }
        if let value = footprintAfterSpeechLoad { speech["footprint_after_speech_load"] = value }
        if let speechError { speech["error"] = speechError }
        if let heard = lastHeard {
            speech["last_heard"] = [
                "audio_s": rounded(heard.audioSeconds),
                "speech_s": rounded(heard.speechSeconds),
                "recognise_ms": rounded(heard.milliseconds),
                "real_time_factor": rounded(heard.milliseconds / 1000 / max(heard.audioSeconds, 0.001), places: 3),
            ] as [String: Any]
        }
        if let spoken = lastSpoken {
            var entry: [String: Any] = [
                "sentences": spoken.sentences,
                "audio_s": rounded(spoken.audioSeconds),
                "synthesis_ms": rounded(spoken.synthesisMilliseconds),
                "real_time_factor": rounded(spoken.synthesisMilliseconds / 1000 / max(spoken.audioSeconds, 0.001), places: 3),
                "first_sound_measured_from": spoken.afterSpeech ? "end of the learner's speech" : "sending",
            ]
            if let value = spoken.firstSoundMilliseconds { entry["first_sound_ms"] = rounded(value) }
            speech["last_spoken"] = entry
        }
        results["speech"] = speech
        guard let data = try? JSONSerialization.data(withJSONObject: results, options: [.prettyPrinted, .sortedKeys]) else {
            return "{}"
        }
        return String(decoding: data, as: UTF8.self)
    }

    private func rounded(_ value: Double, places: Int = 1) -> Double {
        let scale = pow(10, Double(places))
        return value.isFinite ? (value * scale).rounded() / scale : 0
    }
}
