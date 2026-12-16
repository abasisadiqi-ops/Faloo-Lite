import Foundation
import Observation
import UIKit

/// The phone check: loads a model, measures memory and speed, and holds a short conversation,
/// typed or spoken, with replies read aloud.
@MainActor
@Observable
final class ModelCheck {
    struct Heard {
        var audioSeconds: Double
        var milliseconds: Double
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
    }

    struct Spoken {
        var sentences = 0
        var audioSeconds = 0.0
        var synthesisMilliseconds = 0.0
        var firstSoundMilliseconds: Double?
        var afterSpeech = false
    }

    /// A short instruction in the manner of the conversation mode. Personas come later, from a separate file.
    static let system = """
        You are having a relaxed conversation with someone who is learning Malagasy. \
        Speak natural, everyday Malagasy. Reply in one or two short sentences, as a friendly person would. \
        If you are not sure what they mean, ask. Do not correct their mistakes unless they ask you to.
        """

    let engine = LlamaEngine()
    var useGPU = true
    private(set) var loadedFile: String?
    private(set) var loadedSHA256: String?
    private(set) var loadReport: LoadReport?
    private(set) var bench: BenchReport?
    private(set) var lastReply: ReplyStats?
    private(set) var busy = false
    private(set) var activity: String?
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

    // MARK: Speech

    let recogniser = Recogniser()
    let voice = Voice()
    let audio = AudioIO()
    var speakReplies: Bool
    /// 0 for the woman's voice, 1 for the man's.
    var voiceIndex: Int
    /// The voice's speed input; 1.0 is slower than everyday speech.
    var voiceSpeed: Double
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
    private var wantsToListen = false
    private var splitter = SentenceSplitter()
    private var sentences: AsyncStream<String>.Continuation?
    private var speaking: Task<Void, Never>?

    init() {
        limitAtLaunch = DeviceMemory.footprint() + DeviceMemory.available()
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        let marker = support.appendingPathComponent("running.txt")
        self.marker = marker
        interrupted = try? String(contentsOf: marker, encoding: .utf8)
        try? FileManager.default.removeItem(at: marker)
        let saved = UserDefaults.standard
        speakReplies = saved.object(forKey: "speech.speakReplies") as? Bool ?? true
        voiceIndex = min(max(saved.integer(forKey: "speech.voice"), 0), Voice.names.count - 1)
        voiceSpeed = saved.object(forKey: "speech.speed") as? Double ?? 1.5
        refreshMemory()
    }

    var isLoaded: Bool { loadedFile != nil }

    func saveSpeechSettings() {
        defaults.set(speakReplies, forKey: "speech.speakReplies")
        defaults.set(voiceIndex, forKey: "speech.voice")
        defaults.set(voiceSpeed, forKey: "speech.speed")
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

    // MARK: The language model

    func load(fileName: String, url: URL, sha256: String?) async {
        guard !busy else { return }
        busy = true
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
        busy = false
        refreshMemory()
    }

    func unload() async {
        guard !busy else { return }
        stopSpeaking()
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
        busy = true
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
        busy = false
        refreshMemory()
    }

    // MARK: Conversation

    /// Sends a turn. `heard` and `since` are set when the learner spoke it: then the time to the
    /// first sound is measured from the end of their speech.
    func send(_ text: String, heard: Heard? = nil, since: ContinuousClock.Instant? = nil) async {
        let said = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !said.isEmpty, isLoaded, !busy else { return }
        let started = since ?? ContinuousClock.now
        busy = true
        speechError = nil
        stopSpeaking()
        messages.append(Message(fromLearner: true, text: said, heard: heard))
        let turns = messages.map { ChatTurn(fromLearner: $0.fromLearner, text: $0.text) }
        messages.append(Message(fromLearner: false, text: ""))
        let index = messages.count - 1
        let voiced = speakReplies && voiceLoaded
        if voiced { beginSpeaking(replyID: messages[index].id, since: started, afterSpeech: heard != nil) }
        mark("Conversation on \(loadedFile ?? "?")")
        for await event in engine.reply(system: Self.system, turns: turns) {
            switch event {
            case .text(let reply):
                messages[index].text = reply
                if voiced { queue(splitter.take(from: reply, final: false)) }
            case .finished(let stats):
                messages[index].stats = stats
                lastReply = stats
            case .failed(let reason):
                messages[index].text = reason
                messages[index].failed = true
            }
        }
        if voiced {
            if !messages[index].failed { queue(splitter.take(from: messages[index].text, final: true)) }
            sentences?.finish()
            sentences = nil
        }
        mark(nil)
        busy = false
        refreshMemory()
    }

    func newConversation() {
        guard !busy else { return }
        stopSpeaking()
        messages = []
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
        stopSpeaking()
        await voice.unload()
        await recogniser.unload()
        voiceLoaded = false
        recogniserLoaded = false
        footprintAfterSpeechLoad = nil
        refreshMemory()
    }

    var canListen: Bool { recogniserLoaded && isLoaded && !busy }

    func startListening() async {
        guard canListen, !listening, !wantsToListen else { return }
        wantsToListen = true
        speechError = nil
        stopSpeaking()
        do {
            try await audio.startListening()
        } catch {
            wantsToListen = false
            speechError = error.localizedDescription
            return
        }
        guard wantsToListen else {
            // Released while the microphone was starting.
            _ = audio.stopListening()
            return
        }
        listening = true
        listeningStarted = .now
    }

    func stopListening() async {
        wantsToListen = false
        guard listening else { return }
        listening = false
        listeningStarted = nil
        let samples = audio.stopListening()
        let released = ContinuousClock.now
        let seconds = Double(samples.count) / Recogniser.sampleRate
        guard seconds >= 0.3 else {
            speechError = "That was too short to hear. Hold the button while you speak."
            return
        }
        busy = true
        speechActivity = "Writing down what you said"
        mark("Recognising speech")
        let clock = ContinuousClock()
        let start = clock.now
        var said = ""
        var heard: Heard?
        do {
            said = try await recogniser.transcribe(samples)
            heard = Heard(audioSeconds: seconds, milliseconds: (clock.now - start).milliseconds)
            lastHeard = heard
        } catch {
            speechError = error.localizedDescription
        }
        mark(nil)
        speechActivity = nil
        busy = false
        refreshMemory()
        guard let heard else { return }
        guard !said.isEmpty else {
            speechError = "Nothing was heard. Try again, a little closer to the phone."
            return
        }
        await send(said, heard: heard, since: released)
    }

    /// Reads a reply aloud again.
    func say(_ text: String) {
        guard voiceLoaded, !listening else { return }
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
            "schema": "faloo-lite-voice-v1",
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
        if let lastReply {
            results["last_reply"] = [
                "prompt_tokens": lastReply.promptTokens,
                "reused_tokens": lastReply.reusedTokens,
                "first_token_ms": rounded(lastReply.firstTokenMilliseconds),
                "generated_tokens": lastReply.generatedTokens,
                "tokens_per_s": rounded(lastReply.tokensPerSecond),
            ] as [String: Any]
        }
        var speech: [String: Any] = [
            "recogniser_loaded": recogniserLoaded,
            "voice_loaded": voiceLoaded,
            "voice": Voice.names[voiceIndex],
            "speed": rounded(voiceSpeed),
            "speak_replies": speakReplies,
            "turns_spoken_by_learner": messages.filter { $0.heard != nil }.count,
        ]
        if let value = recogniserLoadMilliseconds { speech["recogniser_load_ms"] = rounded(value) }
        if let value = voiceLoadMilliseconds { speech["voice_load_ms"] = rounded(value) }
        if let value = footprintAfterSpeechLoad { speech["footprint_after_speech_load"] = value }
        if let speechError { speech["error"] = speechError }
        if let heard = lastHeard {
            speech["last_heard"] = [
                "audio_s": rounded(heard.audioSeconds),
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
