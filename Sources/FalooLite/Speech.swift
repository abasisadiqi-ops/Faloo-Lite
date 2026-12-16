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

/// Collects microphone audio as 16 kHz mono floats. The tap calls `append` on an audio thread.
final class CaptureBuffer: @unchecked Sendable {
    static let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Recogniser.sampleRate,
                                      channels: 1, interleaved: false)!

    private let lock = NSLock()
    private var converter: AVAudioConverter?
    private var samples: [Float] = []
    private var lastLevel: Float = 0

    func begin(from format: AVAudioFormat) {
        lock.lock()
        defer { lock.unlock() }
        converter = AVAudioConverter(from: format, to: Self.format)
        samples = []
        samples.reserveCapacity(Int(Recogniser.sampleRate * Recogniser.longest))
        lastLevel = 0
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        defer { lock.unlock() }
        guard let converter, samples.count < Int(Recogniser.sampleRate * Recogniser.longest) else { return }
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
        let count = Int(converted.frameLength)
        let chunk = UnsafeBufferPointer(start: data, count: count)
        samples.append(contentsOf: chunk)
        var sum: Float = 0
        for value in chunk { sum += value * value }
        lastLevel = count > 0 ? (sum / Float(count)).squareRoot() : 0
    }

    var level: Float {
        lock.lock()
        defer { lock.unlock() }
        return lastLevel
    }

    var seconds: Double {
        lock.lock()
        defer { lock.unlock() }
        return Double(samples.count) / Recogniser.sampleRate
    }

    func finish() -> [Float] {
        lock.lock()
        defer { lock.unlock() }
        let result = samples
        samples = []
        converter = nil
        return result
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
    private var generation = 0
    let capture = CaptureBuffer()

    /// Buffers scheduled and not yet heard.
    private(set) var queued = 0
    var isSpeaking: Bool { queued > 0 }
    var isListening: Bool { input != nil }

    private func activateSession() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothA2DP])
        try session.setActive(true)
    }

    func startListening() async throws {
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

    /// Stops the microphone and returns what it heard, at 16 kHz.
    func stopListening() -> [Float] {
        guard let engine = input else { return [] }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        input = nil
        return capture.finish()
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
        queued += 1
        let current = generation
        let played = Self.whenPlayed { [weak self] in
            Task { @MainActor in
                guard let self, self.generation == current else { return }
                self.queued = max(self.queued - 1, 0)
            }
        }
        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack, completionHandler: played)
        if !player.isPlaying { player.play() }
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
    }
}

/// Cuts a reply into sentences as it is written, so that the voice can start on the first one.
struct SentenceSplitter {
    private var taken = 0
    /// Longer stretches without an end mark are cut at a comma or a space.
    static let longest = 220

    mutating func reset() { taken = 0 }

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
        return result
    }

    private func append(_ piece: String, to result: inout [String]) {
        let trimmed = piece.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.contains(where: \.isLetter) { result.append(trimmed) }
    }
}
