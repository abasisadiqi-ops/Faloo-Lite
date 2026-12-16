import AVFoundation
import Foundation
import Observation

enum SpeechError: LocalizedError {
    case notLoaded
    case openFailed(String)
    case runFailed(String)
    case unexpectedClasses(Int)
    case microphoneDenied

    var errorDescription: String? {
        switch self {
        case .notLoaded: return "The speech model is not loaded"
        case .openFailed(let reason): return "The speech model could not be opened: \(reason)"
        case .runFailed(let reason): return "The speech model stopped with an error: \(reason)"
        case .unexpectedClasses(let count): return "The recogniser gave \(count) classes, not the expected number"
        case .microphoneDenied: return "Microphone access is off. You can turn it on in Settings."
        }
    }
}

private let errorCapacity = 512

private func message(_ buffer: [CChar]) -> String {
    String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
}

private func openSession(_ path: String, threads: Int32) throws -> OpaquePointer {
    var error = [CChar](repeating: 0, count: errorCapacity)
    guard let session = ortb_open(path, threads, &error, errorCapacity) else {
        throw SpeechError.openFailed(message(error))
    }
    return session
}

/// The Malagasy speech recogniser: darioooooo0o/malagasy-stt-300m (int8 ONNX), greedy CTC, no language model.
actor Recogniser {
    /// The model's output classes, from its onnx/labels.txt. Class 0 is the CTC blank.
    static let labels: [String] = [
        "", " ", "a", "b", "d", "e", "f", "g", "h", "i", "j", "k", "l", "m", "n", "o", "p", "r", "s", "t", "v", "y",
        "z", "\u{E0}", "\u{E2}", "\u{E8}", "\u{E9}", "\u{EA}", "\u{EB}", "\u{EC}", "\u{EE}", "\u{EF}", "\u{F2}",
        "\u{F4}", "\u{F6}", "\u{F9}", "\u{FB}", "\u{FC}", "\u{1EF3}", "\u{E7}", "\u{F1}", "'", "-", "c", "q", "u",
        "w", "x",
    ]
    static let sampleRate = 16_000.0
    /// The model card asks for utterances under 30 s.
    static let longest = 30.0

    private var session: OpaquePointer?

    var isLoaded: Bool { session != nil }

    /// Opens the model and returns how long it took, in milliseconds.
    func load(path: String) throws -> Double {
        unload()
        let clock = ContinuousClock()
        let start = clock.now
        session = try openSession(path, threads: 4)
        return (clock.now - start).milliseconds
    }

    func unload() {
        if let session { ortb_close(session) }
        session = nil
    }

    func transcribe(_ samples: [Float]) throws -> String {
        guard let session else { throw SpeechError.notLoaded }
        let capacity = samples.count / 320 + 16
        var classes = [Int32](repeating: 0, count: capacity)
        var width: Int64 = 0
        var error = [CChar](repeating: 0, count: errorCapacity)
        let frames = samples.withUnsafeBufferPointer { audio in
            classes.withUnsafeMutableBufferPointer { output in
                ortb_recognise(session, audio.baseAddress, Int64(audio.count), output.baseAddress, Int64(capacity),
                               &width, &error, errorCapacity)
            }
        }
        guard frames >= 0 else { throw SpeechError.runFailed(message(error)) }
        guard Int(width) == Self.labels.count else { throw SpeechError.unexpectedClasses(Int(width)) }
        var text = ""
        var previous: Int32 = -1
        for frame in 0..<Int(frames) {
            let label = classes[frame]
            if label != 0 && label != previous { text += Self.labels[Int(label)] }
            previous = label
        }
        return text.split(separator: " ").joined(separator: " ")
    }
}

/// The MGVoca voice (darioooooo0o/malagasy-tts-mgvoca): one sentence of Malagasy text to 24 kHz audio.
actor Voice {
    static let sampleRate = 24_000.0
    /// The model's longest input, in tokens.
    static let maxTokens = 512
    static let names = ["Woman", "Man"]

    private var session: OpaquePointer?

    var isLoaded: Bool { session != nil }

    func load(path: String) throws -> Double {
        unload()
        let clock = ContinuousClock()
        let start = clock.now
        session = try openSession(path, threads: 2)
        return (clock.now - start).milliseconds
    }

    func unload() {
        if let session { ortb_close(session) }
        session = nil
    }

    /// The audio for one sentence, or nil when it has nothing to pronounce. `voice` is 0 for the woman, 1 for the man.
    func speak(_ text: String, voice: Int, speed: Float) throws -> [Float]? {
        guard let session else { throw SpeechError.notLoaded }
        guard var tokens = MalagasyText.tokens(for: text) else { return nil }
        if tokens.ids.count > Self.maxTokens {
            tokens.ids = Array(tokens.ids.prefix(Self.maxTokens - 1)) + [tokens.ids.last ?? 2]
            tokens.stress = Array(tokens.stress.prefix(Self.maxTokens - 1)) + [0]
        }
        var output: UnsafeMutablePointer<Float>?
        var error = [CChar](repeating: 0, count: errorCapacity)
        let ids = tokens.ids
        let stress = tokens.stress
        let count = ids.withUnsafeBufferPointer { idBuffer in
            stress.withUnsafeBufferPointer { stressBuffer in
                ortb_speak(session, idBuffer.baseAddress, stressBuffer.baseAddress, Int64(idBuffer.count),
                           Int64(voice), speed, 0, 1, &output, &error, errorCapacity)
            }
        }
        defer { ortb_free(output) }
        guard count >= 0, let pointer = output else { throw SpeechError.runFailed(message(error)) }
        var samples = Array(UnsafeBufferPointer(start: pointer, count: Int(count)))
        // As in the model's own example: scale down only if the peak would clip.
        let peak = samples.reduce(Float(0)) { max($0, abs($1)) }
        if peak > 0.99 {
            let scale = 0.99 / peak
            for index in samples.indices { samples[index] *= scale }
        }
        return samples
    }
}

/// What the speech detector has heard since listening began.
struct Activity: Sendable {
    var seconds = 0.0
    /// Time judged to be speech.
    var speechSeconds = 0.0
    /// Silence since the last speech, or since the start if there was none.
    var silenceSeconds = 0.0
    /// The latest frame's level, from 0 to 1, for a meter.
    var level: Float = 0
    /// Audio held now; silence before the speech is dropped, apart from a short lead-in.
    var bufferedSeconds = 0.0
    /// Speech within the last half second: steady speech, not a single loud moment.
    var recentSpeechSeconds = 0.0
}

/// Collects microphone audio as 16 kHz mono floats, and tells speech from silence in 20 ms frames
/// against a noise floor that follows the room. The tap calls `append` on an audio thread.
final class CaptureBuffer: @unchecked Sendable {
    static let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Recogniser.sampleRate,
                                      channels: 1, interleaved: false)!
    /// 20 ms at 16 kHz.
    static let frame = 320
    /// Speech must be this far above the noise floor, in decibels.
    static let margin: Float = 12
    /// And above this level, in decibels below full scale.
    static let quietest: Float = -55
    /// While the voice plays, what is left of it after echo cancellation must not count as speech.
    static let strictMargin: Float = 18
    /// Silence kept before the first speech, so that its start is not lost.
    static let leadIn = 0.5

    private let lock = NSLock()
    private var converter: AVAudioConverter?
    private var recording = true
    private var strictness = false
    private var samples: [Float] = []
    private var analysed = 0
    private var floor: Float = 0
    private var hasFloor = false
    private var activity = Activity()
    private var firstSpeech: Int?
    private var lastSpeech: Int?
    /// Whether each of the last 25 frames (half a second) was speech.
    private var recent = [Bool](repeating: false, count: 25)
    private var recentIndex = 0

    private static func converter(from format: AVAudioFormat) -> AVAudioConverter? {
        let converter = AVAudioConverter(from: format, to: Self.format)
        // Voice processing may give more than one channel.
        converter?.downmix = true
        return converter
    }

    /// Starts a recording from a new microphone.
    func begin(from format: AVAudioFormat) {
        lock.lock()
        defer { lock.unlock() }
        converter = Self.converter(from: format)
        samples = []
        resetAnalysis(keepFloor: false)
        recording = true
    }

    /// Takes a microphone that stays on, without recording until `restart`.
    func prepare(from format: AVAudioFormat) {
        lock.lock()
        defer { lock.unlock() }
        converter = Self.converter(from: format)
        samples = []
        resetAnalysis(keepFloor: false)
        recording = false
    }

    /// Starts a new recording from the same microphone, keeping what it has learned of the room.
    func restart() {
        lock.lock()
        defer { lock.unlock() }
        samples = []
        resetAnalysis(keepFloor: true)
        recording = true
    }

    /// Set while the voice plays: speech must then be louder to count.
    var strict: Bool {
        get {
            lock.lock()
            defer { lock.unlock() }
            return strictness
        }
        set {
            lock.lock()
            strictness = newValue
            lock.unlock()
        }
    }

    private func resetAnalysis(keepFloor: Bool) {
        analysed = 0
        if !keepFloor {
            floor = 0
            hasFloor = false
        }
        activity = Activity()
        firstSpeech = nil
        lastSpeech = nil
        recent = [Bool](repeating: false, count: recent.count)
        recentIndex = 0
    }

    /// Judges each new 20 ms frame. Called with the lock held.
    private func analyse() {
        let frameSeconds = Double(Self.frame) / Recogniser.sampleRate
        let margin = strictness ? Self.strictMargin : Self.margin
        while analysed + Self.frame <= samples.count {
            var sum: Float = 0
            for index in analysed..<(analysed + Self.frame) { sum += samples[index] * samples[index] }
            let decibels = 20 * log10(max((sum / Float(Self.frame)).squareRoot(), 0.000_001))
            // Ignore digital-zero buffers so initial iOS silence does not collapse the adaptive floor.
            let validFloorSample = decibels > -90
            let clamped = max(decibels, -72)
            if !hasFloor && validFloorSample {
                floor = clamped
                hasFloor = true
            }
            activity.seconds += frameSeconds
            let currentFloor = hasFloor ? floor : -72
            let speech = decibels > max(currentFloor + margin, Self.quietest)
            if speech {
                activity.speechSeconds += frameSeconds
                activity.silenceSeconds = 0
                if firstSpeech == nil { firstSpeech = analysed }
                lastSpeech = analysed + Self.frame
            } else {
                activity.silenceSeconds += frameSeconds
                if validFloorSample {
                    // The floor drops towards quieter room frames (clamped at -72 dBFS) and rises slowly.
                    floor = clamped < floor ? clamped : floor + (clamped - floor) * 0.01
                }
            }
            recent[recentIndex] = speech
            recentIndex = (recentIndex + 1) % recent.count
            activity.recentSpeechSeconds = Double(recent.filter { $0 }.count) * frameSeconds
            activity.level = min(max((decibels + 60) / 60, 0), 1)
            analysed += Self.frame
        }
        // Before any speech, keep only a short lead-in, so that a microphone left on does not fill up.
        let leadIn = Int(Self.leadIn * Recogniser.sampleRate)
        if firstSpeech == nil && samples.count > 4 * leadIn {
            let drop = samples.count - leadIn
            samples.removeFirst(drop)
            analysed -= drop
        }
        activity.bufferedSeconds = Double(samples.count) / Recogniser.sampleRate
    }

    var current: Activity {
        lock.lock()
        defer { lock.unlock() }
        return activity
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        defer { lock.unlock() }
        guard let converter, recording, samples.count < Int(Recogniser.sampleRate * Recogniser.longest) else { return }
        let ratio = Self.format.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64
        guard let converted = AVAudioPCMBuffer(pcmFormat: Self.format, frameCapacity: capacity) else { return }
        var supplied = false
        var error: NSError?
        _ = converter.convert(to: converted, error: &error) { _, status in
            if supplied {
                status.pointee = .noDataNow
                return nil
            }
            supplied = true
            status.pointee = .haveData
            return buffer
        }
        guard error == nil, let data = converted.floatChannelData?[0] else { return }
        samples.append(contentsOf: UnsafeBufferPointer(start: data, count: Int(converted.frameLength)))
        analyse()
    }

    /// Everything heard, trimmed to the speech with 0.4 s either side if any speech was found,
    /// the silence since the speech ended, and whether any speech frame exceeded the threshold.
    func finish() -> (samples: [Float], trailingSilence: Double, hasSpeech: Bool) {
        lock.lock()
        defer { lock.unlock() }
        var result = samples
        var trailing = 0.0
        let detected = firstSpeech != nil && lastSpeech != nil
        if let first = firstSpeech, let last = lastSpeech {
            let keep = Int(0.4 * Recogniser.sampleRate)
            result = Array(samples[max(first - keep, 0)..<min(last + keep, samples.count)])
            trailing = Double(samples.count - last) / Recogniser.sampleRate
        }
        samples = []
        resetAnalysis(keepFloor: true)
        recording = false
        return (result, trailing, detected)
    }
}

/// The microphone for the recogniser and the loudspeaker for the voice.
@MainActor
@Observable
final class AudioIO {
    private let output = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let voiceFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Voice.sampleRate,
                                            channels: 1, interleaved: false)!
    private var connected = false
    private var input: AVAudioEngine?
    /// One engine for the microphone and the voice together, with the system's echo cancellation.
    private var duplex: AVAudioEngine?
    private let duplexPlayer = AVAudioPlayerNode()
    private var duplexRecording = false
    private var generation = 0
    let capture = CaptureBuffer()
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var duplexObserver: NSObjectProtocol?
    /// Called when iOS takes the audio away (a call, Siri) or the audio route changes under the duplex engine.
    @ObservationIgnored var onInterruption: (() -> Void)?

    /// Buffers scheduled and not yet heard.
    private(set) var queued = 0
    var isSpeaking: Bool { queued > 0 }
    var isListening: Bool { input != nil || duplexRecording }
    /// The microphone stays on, with echo cancellation, so that the learner can talk over the voice.
    var isDuplex: Bool { duplex != nil }

    init() {
        observers.append(NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
        ) { [weak self] note in
            let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            guard raw == AVAudioSession.InterruptionType.began.rawValue else { return }
            MainActor.assumeIsolated { self?.onInterruption?() }
        })
    }

    private func activateSession() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .default,
                                options: [.defaultToSpeaker, .allowBluetooth, .allowBluetoothA2DP])
        try session.setActive(true)
    }

    /// Starts the engine that keeps the microphone on beside the voice, with the system's voice processing
    /// (echo cancellation). Nothing is recorded until `startListening`.
    func startDuplex() async throws {
        guard duplex == nil else { return }
        guard await AVAudioApplication.requestRecordPermission() else { throw SpeechError.microphoneDenied }
        stopSpeaking()
        if input != nil { cancelListening() }
        if output.isRunning { output.stop() }
        try activateSession()
        let engine = AVAudioEngine()
        let node = engine.inputNode
        try node.setVoiceProcessingEnabled(true)
        engine.attach(duplexPlayer)
        engine.connect(duplexPlayer, to: engine.mainMixerNode, format: voiceFormat)
        let format = node.outputFormat(forBus: 0)
        capture.prepare(from: format)
        node.installTap(onBus: 0, bufferSize: 4096, format: format, block: Self.tap(into: capture))
        engine.prepare()
        do {
            try engine.start()
        } catch {
            node.removeTap(onBus: 0)
            engine.detach(duplexPlayer)
            throw error
        }
        duplex = engine
        duplexRecording = false
        // A new audio route (headphones, Bluetooth) stops the engine, and the microphone's format may change
        // under the tap; start again cleanly on the next turn. A notice while the engine runs is ignored.
        duplexObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let current = self.duplex, !current.isRunning else { return }
                self.stopDuplex()
                self.onInterruption?()
            }
        }
    }

    func stopDuplex() {
        guard let engine = duplex else { return }
        if let duplexObserver { NotificationCenter.default.removeObserver(duplexObserver) }
        duplexObserver = nil
        generation += 1
        queued = 0
        duplexPlayer.stop()
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        engine.detach(duplexPlayer)
        duplex = nil
        duplexRecording = false
        _ = capture.finish()
    }

    func startListening() async throws {
        if duplex != nil {
            capture.restart()
            duplexRecording = true
            return
        }
        guard input == nil else { return }
        guard await AVAudioApplication.requestRecordPermission() else { throw SpeechError.microphoneDenied }
        stopSpeaking()
        try activateSession()
        let engine = AVAudioEngine()
        let node = engine.inputNode
        let format = node.outputFormat(forBus: 0)
        capture.begin(from: format)
        node.installTap(onBus: 0, bufferSize: 4096, format: format, block: Self.tap(into: capture))
        engine.prepare()
        do {
            try engine.start()
        } catch {
            node.removeTap(onBus: 0)
            throw error
        }
        input = engine
    }

    /// Stops the microphone and returns what it heard at 16 kHz, trimmed to the speech, the silence
    /// since the speech ended, and whether speech exceeded the room floor.
    func stopListening() -> (samples: [Float], trailingSilence: Double, hasSpeech: Bool) {
        if duplex != nil {
            guard duplexRecording else { return ([], 0, false) }
            duplexRecording = false
            return capture.finish()
        }
        guard let engine = input else { return ([], 0, false) }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        input = nil
        return capture.finish()
    }

    /// Stops the microphone and forgets what it heard.
    func cancelListening() {
        _ = stopListening()
    }

    /// Queues 24 kHz samples to be heard after anything already queued.
    func play(_ samples: [Float]) throws {
        guard !samples.isEmpty,
              let buffer = AVAudioPCMBuffer(pcmFormat: voiceFormat, frameCapacity: AVAudioFrameCount(samples.count)),
              let channel = buffer.floatChannelData?[0] else { return }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { source in
            channel.update(from: source.baseAddress!, count: samples.count)
        }
        if let duplex, !duplex.isRunning {
            // Stopped by a change of route: restarting it with the old tap could fail, so start over.
            stopDuplex()
            onInterruption?()
            return
        }
        let node: AVAudioPlayerNode
        if duplex != nil {
            // Through the duplex engine, so that echo cancellation knows what the voice is saying.
            node = duplexPlayer
        } else {
            if !connected {
                output.attach(player)
                output.connect(player, to: output.mainMixerNode, format: voiceFormat)
                connected = true
            }
            if !output.isRunning {
                try activateSession()
                output.prepare()
                try output.start()
            }
            node = player
        }
        queued += 1
        let current = generation
        let played = Self.whenPlayed { [weak self] in
            Task { @MainActor in
                guard let self, self.generation == current else { return }
                self.queued = max(self.queued - 1, 0)
            }
        }
        node.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack, completionHandler: played)
        if !node.isPlaying { node.play() }
    }

    // The audio engine calls these on its own threads, so they are made outside the main actor.
    nonisolated private static func tap(into capture: CaptureBuffer) -> AVAudioNodeTapBlock {
        { buffer, _ in capture.append(buffer) }
    }

    nonisolated private static func whenPlayed(_ action: @escaping @Sendable () -> Void) -> AVAudioPlayerNodeCompletionHandler {
        { _ in action() }
    }

    func stopSpeaking() {
        generation += 1
        queued = 0
        if connected { player.stop() }
        if duplex != nil { duplexPlayer.stop() }
    }
}

/// Cuts a reply into sentences as it is written, so that the voice can start on the first one.
struct SentenceSplitter {
    private var taken = 0
    private var emitted = 0
    /// Longer stretches without an end mark are cut at a comma or a space.
    static let longest = 220
    /// The first piece of a reply is cut at a comma once it is this long, so the voice starts sooner
    /// without chopping short opening clauses in half.
    static let firstPiece = 42

    mutating func reset() {
        taken = 0
        emitted = 0
    }

    /// The sentences completed since the last call. With `final`, the rest of the text as well.
    mutating func take(from text: String, final: Bool) -> [String] {
        let characters = Array(text)
        if taken > characters.count { taken = characters.count }
        var result: [String] = []
        var start = taken
        var index = taken
        while index < characters.count {
            let character = characters[index]
            var end: Int?
            if character == "\n" {
                end = index + 1
            } else if ".?!\u{2026}".contains(character) {
                var next = index + 1
                while next < characters.count, ".?!\u{2026}\"'\u{BB}\u{201D})".contains(characters[next]) { next += 1 }
                if next < characters.count {
                    if characters[next].isWhitespace { end = next }
                } else if final {
                    end = next
                }
                index = next - 1
            } else if character == ",", emitted == 0, result.isEmpty, index - start >= Self.firstPiece,
                      index + 1 < characters.count, characters[index + 1].isWhitespace {
                end = index + 1
            } else if index - start >= Self.longest {
                let window = characters[start...index]
                if let cut = window.lastIndex(where: { $0 == "," }) ?? window.lastIndex(where: { $0 == " " }), cut > start {
                    end = cut + 1
                }
            }
            if let end {
                append(String(characters[start..<end]), to: &result)
                start = end
                index = end
                continue
            }
            index += 1
        }
        if final, start < characters.count {
            append(String(characters[start...]), to: &result)
            start = characters.count
        }
        taken = start
        emitted += result.count
        return result
    }

    private func append(_ piece: String, to result: inout [String]) {
        let trimmed = piece.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.contains(where: \.isLetter) { result.append(trimmed) }
    }
}
