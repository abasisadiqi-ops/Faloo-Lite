import Foundation
import llama

struct LoadReport: Sendable {
    var description: String
    var fileBytes: UInt64
    var parameters: UInt64
    var gpu: Bool
    var milliseconds: Double
    var footprintBefore: UInt64
    var footprintAfter: UInt64
    var availableAfter: UInt64
    var thinkingTemplate: Bool
    var systemInfo: String
}

struct BenchReport: Sendable {
    var promptTokens: Int
    var prefillMilliseconds: Double
    var firstTokenMilliseconds: Double
    var generatedTokens: Int
    var generationMilliseconds: Double
    var peakFootprint: UInt64
    var minimumAvailable: UInt64

    var prefillPerSecond: Double { Double(promptTokens) / (prefillMilliseconds / 1000) }
    var generationPerSecond: Double { Double(max(generatedTokens - 1, 0)) / (generationMilliseconds / 1000) }
}

struct ReplyStats: Sendable {
    /// Tokens read for this reply: the new turn only, when the conversation so far was kept.
    var promptTokens: Int
    /// Tokens of the conversation so far that were kept from the previous reply.
    var reusedTokens: Int
    var firstTokenMilliseconds: Double
    var generatedTokens: Int
    var tokensPerSecond: Double
    /// The learner spoke before the reply was finished, so it was cut off.
    var stopped: Bool
}

/// Set from outside the engine to end the reply being written; read between tokens.
final class StopSignal: @unchecked Sendable {
    private let lock = NSLock()
    private var generation = 0
    private var stoppedGeneration = 0

    func begin() -> Int {
        lock.lock()
        defer { lock.unlock() }
        generation += 1
        return generation
    }

    func stopCurrent() {
        lock.lock()
        stoppedGeneration = generation
        lock.unlock()
    }

    func isStopped(generation id: Int) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return stoppedGeneration >= id
    }
}

struct ChatTurn: Sendable, Equatable, Codable {
    var fromLearner: Bool
    var text: String
}

enum ReplyEvent: Sendable {
    /// The whole reply so far.
    case text(String)
    case finished(ReplyStats)
    case failed(String)
}

enum EngineError: LocalizedError {
    case notLoaded
    case loadFailed
    case contextFailed
    case batchFull(Int32)
    case decodeFailed(Int32)
    case tokenizeFailed

    var errorDescription: String? {
        switch self {
        case .notLoaded: return "No model is loaded"
        case .loadFailed: return "The model file could not be loaded"
        case .contextFailed: return "The model loaded, but its working memory could not be set up"
        case .batchFull(let code): return "The batch could not take another token (\(code))"
        case .decodeFailed(let code): return "The model stopped with an error (\(code))"
        case .tokenizeFailed: return "The text could not be split into tokens"
        }
    }
}

/// Runs one GGUF model with llama.cpp, off the main thread.
actor LlamaEngine {
    private var model: OpaquePointer?
    private var context: OpaquePointer?
    private var vocab: OpaquePointer?
    private var batch: OpaquePointer?
    private var sampler: UnsafeMutablePointer<llama_sampler>?
    private var thinkingTemplate = false

    // The conversation already in the model's memory, so that the next reply reads only the new turn.
    private var cached: [llama_token] = []
    private var cachedSystem: String?
    private var cachedTurns: [ChatTurn] = []
    /// Tokens that close the last reply; they are read at the start of the next turn.
    private var pendingTail: [llama_token] = []
    private nonisolated let stopSignal = StopSignal()

    private static let chunk = 512
    private static let contextLength: UInt32 = 4096
    static let maxReplyTokens = 256

    init() {
        llama_backend_init()
    }

    // MARK: Loading

    func load(path: String, gpu: Bool) throws -> LoadReport {
        unload()
        let before = DeviceMemory.footprint()
        let clock = ContinuousClock()
        let start = clock.now

        var modelParams = llama_model_default_params()
        modelParams.n_gpu_layers = gpu ? -1 : 0
        guard let model = llama_model_load_from_file(path, modelParams) else { throw EngineError.loadFailed }

        let threads = Int32(max(1, min(4, ProcessInfo.processInfo.activeProcessorCount - 2)))
        var contextParams = llama_context_default_params()
        contextParams.n_ctx = Self.contextLength
        contextParams.n_batch = UInt32(Self.chunk)
        contextParams.n_ubatch = UInt32(Self.chunk)
        contextParams.n_threads = threads
        contextParams.n_threads_batch = threads
        guard let context = llama_init_from_model(model, contextParams) else {
            llama_model_free(model)
            throw EngineError.contextFailed
        }

        let chain = llama_sampler_chain_init(llama_sampler_chain_default_params())
        llama_sampler_chain_add(chain, llama_sampler_init_top_k(20))
        llama_sampler_chain_add(chain, llama_sampler_init_top_p(0.8, 1))
        llama_sampler_chain_add(chain, llama_sampler_init_temp(0.7))
        llama_sampler_chain_add(chain, llama_sampler_init_dist(UInt32.random(in: 1...UInt32.max)))

        self.model = model
        self.context = context
        self.vocab = llama_model_get_vocab(model)
        self.batch = llama_batch_ext_init(context)
        self.sampler = chain
        if let template = llama_model_chat_template(model, nil) {
            thinkingTemplate = String(cString: template).contains("<think>")
        } else {
            thinkingTemplate = false
        }
        let elapsed = clock.now - start

        let descriptionCapacity = 256
        var buffer = [CChar](repeating: 0, count: descriptionCapacity)
        let length = llama_model_desc(model, &buffer, descriptionCapacity)
        let description = String(decoding: buffer.prefix(Int(max(length, 0))).map { UInt8(bitPattern: $0) }, as: UTF8.self)

        return LoadReport(
            description: description,
            fileBytes: llama_model_size(model),
            parameters: llama_model_n_params(model),
            gpu: gpu,
            milliseconds: elapsed.milliseconds,
            footprintBefore: before,
            footprintAfter: DeviceMemory.footprint(),
            availableAfter: DeviceMemory.available(),
            thinkingTemplate: thinkingTemplate,
            systemInfo: String(cString: llama_print_system_info()))
    }

    func unload() {
        forgetConversation()
        if let sampler { llama_sampler_free(sampler) }
        if let batch { llama_batch_ext_free(batch) }
        if let context { llama_free(context) }
        if let model { llama_model_free(model) }
        sampler = nil
        batch = nil
        context = nil
        vocab = nil
        model = nil
    }

    // MARK: Speed test

    /// Reads a prompt of `promptTokens` tokens, about the size of a real turn with memory and
    /// recent history, then generates `generate` tokens. Token content does not affect speed.
    func bench(promptTokens: Int = 1024, generate: Int = 64) throws -> BenchReport {
        guard let context, let sampler, let vocab else { throw EngineError.notLoaded }
        clearMemory()
        forgetConversation()
        llama_sampler_reset(sampler)
        let span = max(Int(llama_vocab_n_tokens(vocab)) - 2000, 1)
        let prompt = (0..<promptTokens).map { llama_token(1000 + $0 % span) }

        var peak = DeviceMemory.footprint()
        var lowest = DeviceMemory.available()
        func sampleMemory() {
            peak = max(peak, DeviceMemory.footprint())
            lowest = min(lowest, DeviceMemory.available())
        }

        let clock = ContinuousClock()
        let start = clock.now
        try decode(prompt, from: 0)
        llama_synchronize(context)
        let prefill = clock.now - start
        sampleMemory()

        var token = llama_sampler_sample(sampler, context, -1)
        let firstToken = clock.now - start
        let generationStart = clock.now
        var produced = 1
        var position = Int32(promptTokens)
        while produced < generate {
            try decode([token], from: position)
            position += 1
            token = llama_sampler_sample(sampler, context, -1)
            produced += 1
            if produced % 16 == 0 { sampleMemory() }
        }
        llama_synchronize(context)
        let generation = clock.now - generationStart
        sampleMemory()
        clearMemory()

        return BenchReport(
            promptTokens: promptTokens,
            prefillMilliseconds: prefill.milliseconds,
            firstTokenMilliseconds: firstToken.milliseconds,
            generatedTokens: produced,
            generationMilliseconds: generation.milliseconds,
            peakFootprint: peak,
            minimumAvailable: lowest)
    }

    // MARK: Conversation

    nonisolated func reply(system: String, turns: [ChatTurn],
                           maxTokens: Int = maxReplyTokens,
                           maxSentences: Int? = nil) -> AsyncStream<ReplyEvent> {
        let tokenLimit = max(16, min(maxTokens, Int(Self.contextLength) - 128))
        let turnID = stopSignal.begin()
        return AsyncStream { continuation in
            let task = Task {
                await self.generate(system: system, turns: turns, maxTokens: tokenLimit,
                                    maxSentences: maxSentences, turnID: turnID, into: continuation)
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Ends the reply being written after the current token. What was written stays in the
    /// conversation and in the model's memory, so the next turn continues from it.
    nonisolated func stopReply() {
        stopSignal.stopCurrent()
    }

    private func generate(system: String, turns: [ChatTurn], maxTokens: Int, maxSentences: Int?,
                          turnID: Int, into continuation: AsyncStream<ReplyEvent>.Continuation) {
        defer { continuation.finish() }
        guard let context, let sampler, let vocab else {
            continuation.yield(.failed(EngineError.notLoaded.localizedDescription))
            return
        }
        do {
            guard let learner = turns.last, learner.fromLearner else { throw EngineError.tokenizeFailed }
            let history = Array(turns.dropLast())
            let limit = Int(Self.contextLength) - maxTokens - 64
            var tokens: [llama_token] = []
            var kept = turns
            var reused = 0
            if cachedSystem == system, cachedTurns == history, !cached.isEmpty {
                let next = try tokenize(newTurn(learner.text), special: false)
                if cached.count + pendingTail.count + next.count <= limit {
                    tokens = pendingTail + next
                    reused = cached.count
                }
            }
            if reused == 0 {
                tokens = try tokenize(prompt(system: system, turns: kept))
                while tokens.count > limit, kept.count > 1 {
                    kept.removeFirst()
                    // Keep the oldest retained turn aligned on a learner turn where possible.
                    if kept.count > 1, let first = kept.first, !first.fromLearner {
                        kept.removeFirst()
                    }
                    tokens = try tokenize(prompt(system: system, turns: kept))
                }
                if tokens.count > limit {
                    tokens = Array(tokens.suffix(limit))
                }
                clearMemory()
                cached = []
            }
            // Until this reply ends cleanly, the memory does not match any conversation.
            forgetConversation(keepTokens: true)

            let clock = ContinuousClock()
            let start = clock.now
            try decode(tokens, from: Int32(cached.count))
            cached += tokens
            var firstTokenAt: ContinuousClock.Instant?
            var generated = 0
            var pending: [UInt8] = []
            var raw = ""
            var trimmedAtSentenceCap = false
            var stoppedByUser = false

            while generated < maxTokens && !Task.isCancelled {
                if stopSignal.isStopped(generation: turnID) {
                    stoppedByUser = true
                    break
                }
                let token = llama_sampler_sample(sampler, context, -1)
                if llama_vocab_is_eog(vocab, token) { break }
                generated += 1
                if firstTokenAt == nil { firstTokenAt = clock.now }
                pending += piece(token)
                if let text = String(bytes: pending, encoding: .utf8) {
                    raw += text
                    pending.removeAll()
                } else if pending.count > 8 {
                    raw += String(decoding: pending, as: UTF8.self)
                    pending.removeAll()
                }
                if let end = raw.range(of: "<|im_end|>") {
                    raw = String(raw[..<end.lowerBound])
                    break
                }
                let shown = Self.visible(raw)
                let withBreak = raw.hasSuffix("\n") ? shown + "\n" : shown
                if let cap = maxSentences, let capped = Self.trimToSentences(withBreak, limit: cap) {
                    raw = capped
                    trimmedAtSentenceCap = true
                    continuation.yield(.text(capped))
                    break
                }
                // Even without a fixed sentence cap, end cleanly at a sentence boundary once near maxTokens
                // so natural replies never stop mid-word.
                if maxSentences == nil && generated >= max(maxTokens - 32, 32),
                   let naturalEnd = Self.endsCleanly(withBreak) {
                    raw = naturalEnd
                    trimmedAtSentenceCap = true
                    continuation.yield(.text(naturalEnd))
                    break
                }
                continuation.yield(.text(shown))
                try decode([token], from: Int32(cached.count))
                cached.append(token)
            }
            if stopSignal.isStopped(generation: turnID) { stoppedByUser = true }
            let reply = Self.visible(raw)
            continuation.yield(.text(reply))
            // Keep KV cache only when the cached tokens match the visible reply text cleanly.
            let rawWasClean = !trimmedAtSentenceCap
                && !raw.contains("<think>")
                && !raw.contains("</think>")
                && reply == raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !Task.isCancelled && rawWasClean {
                cachedSystem = system
                // The full history, as the caller sends it: when the oldest turns were trimmed, the memory
                // holds the trimmed conversation, and the next turn continues from it.
                cachedTurns = history + [learner, ChatTurn(fromLearner: false, text: reply)]
                pendingTail = try tokenize("<|im_end|>\n", special: false)
            } else {
                forgetConversation()
            }

            let end = clock.now
            let first = firstTokenAt ?? end
            let speaking = (end - first).milliseconds
            continuation.yield(.finished(ReplyStats(
                promptTokens: tokens.count,
                reusedTokens: reused,
                firstTokenMilliseconds: (first - start).milliseconds,
                generatedTokens: generated,
                tokensPerSecond: speaking > 0 ? Double(max(generated - 1, 0)) / (speaking / 1000) : 0,
                stopped: stoppedByUser)))
        } catch {
            forgetConversation()
            continuation.yield(.failed(error.localizedDescription))
        }
    }

    /// Returns the text trimmed to `limit` completed sentences once the model finishes that many,
    /// counting both sentence-ending punctuation and completed newline clauses so list outputs cannot
    /// bypass the cap.
    private static func trimToSentences(_ text: String, limit: Int) -> String? {
        guard limit > 0 else { return nil }
        let chars = Array(text)
        var sentences = 0
        var index = 0
        var lastLetter = false
        while index < chars.count {
            let c = chars[index]
            if c.isLetter {
                lastLetter = true
            } else if c == "\n", lastLetter {
                sentences += 1
                if sentences >= limit {
                    return String(chars[..<index]).trimmingCharacters(in: .whitespacesAndNewlines)
                }
                lastLetter = false
            } else if ".?!\u{2026}".contains(c), lastLetter {
                var end = index + 1
                while end < chars.count, ".?!\u{2026}\"'\u{BB}\u{201D})".contains(chars[end]) { end += 1 }
                let confirmed = end < chars.count
                    ? chars[end].isWhitespace
                    : (c != "." && end >= 12)
                if confirmed {
                    sentences += 1
                    if sentences >= limit {
                        return String(chars[..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                    lastLetter = false
                }
                index = end
                continue
            }
            index += 1
        }
        return nil
    }

    /// Returns trimmed text if it already ends cleanly at sentence-ending punctuation or a newline.
    private static func endsCleanly(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 20, let last = trimmed.last else { return nil }
        if ".?!\u{2026}\"'\u{BB}\u{201D})".contains(last) {
            // Confirm there is sentence-ending punctuation near the tail (not just a lone quote).
            let tail = trimmed.suffix(2)
            if tail.contains(where: { ".?!\u{2026}".contains($0) }) {
                return trimmed
            }
        }
        if text.hasSuffix("\n") {
            return trimmed
        }
        return nil
    }

    /// Forgets which conversation the memory holds, so that the next reply starts afresh.
    private func forgetConversation(keepTokens: Bool = false) {
        cachedSystem = nil
        cachedTurns = []
        pendingTail = []
        if !keepTokens { cached = [] }
    }

    /// The learner's new turn and the opening of the reply, in the same format as `prompt`.
    private func newTurn(_ text: String) -> String {
        var turn = "<|im_start|>user\n\(text)<|im_end|>\n<|im_start|>assistant\n"
        if thinkingTemplate { turn += "<think>\n\n</think>\n\n" }
        return turn
    }

    /// Qwen-style chat format. When the model's template has a thinking block, an empty one
    /// is supplied so that the model answers at once.
    private func prompt(system: String, turns: [ChatTurn]) -> String {
        var text = "<|im_start|>system\n\(system)<|im_end|>\n"
        for turn in turns {
            text += "<|im_start|>\(turn.fromLearner ? "user" : "assistant")\n\(turn.text)<|im_end|>\n"
        }
        text += "<|im_start|>assistant\n"
        if thinkingTemplate { text += "<think>\n\n</think>\n\n" }
        return text
    }

    /// The reply without any thinking block or stray markdown list formatting the model may produce.
    private static func visible(_ raw: String) -> String {
        var text = raw
        while let open = text.range(of: "<think>") {
            if let close = text.range(of: "</think>", range: open.upperBound..<text.endIndex) {
                text.removeSubrange(open.lowerBound..<close.upperBound)
            } else {
                text.removeSubrange(open.lowerBound..<text.endIndex)
            }
        }
        text = text.replacingOccurrences(of: "**", with: "")
        let cleanedLines = text
            .components(separatedBy: .newlines)
            .map { line -> String in
                var s = line.trimmingCharacters(in: .whitespaces)
                for prefix in ["### ", "## ", "# ", "- ", "* ", "• "] {
                    if s.hasPrefix(prefix) {
                        s = String(s.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
                        break
                    }
                }
                return s
            }
            .filter { !$0.isEmpty }
        return cleanedLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: llama.cpp helpers

    private func clearMemory() {
        if let context { llama_memory_clear(llama_get_memory(context), true) }
    }

    /// Feeds tokens in pieces of `chunk`, asking for logits only for the last token.
    private func decode(_ tokens: [llama_token], from start: Int32) throws {
        guard let context, let batch else { throw EngineError.notLoaded }
        var index = 0
        while index < tokens.count {
            let end = min(index + Self.chunk, tokens.count)
            llama_batch_ext_clear(batch)
            for position in index..<end {
                let slot = llama_batch_ext_add_token(batch, 0, tokens[position])
                guard slot >= 0 else { throw EngineError.batchFull(slot) }
                var pos = start + Int32(position)
                llama_batch_ext_set_pos(batch, slot, &pos)
                llama_batch_ext_set_output_logits(batch, slot, position == tokens.count - 1)
            }
            let result = llama_process(context, LLAMA_PROCESS_TYPE_DECODE, batch)
            guard result == 0 else { throw EngineError.decodeFailed(result) }
            index = end
        }
    }

    /// `special` adds the model's start-of-text token, if it has one; continuations leave it out.
    private func tokenize(_ text: String, special: Bool = true) throws -> [llama_token] {
        guard let vocab else { throw EngineError.notLoaded }
        let length = Int32(text.utf8.count)
        var capacity = length + 8
        var tokens = [llama_token](repeating: 0, count: Int(capacity))
        var count = llama_tokenize(vocab, text, length, &tokens, capacity, special, true)
        if count < 0 {
            capacity = -count
            tokens = [llama_token](repeating: 0, count: Int(capacity))
            count = llama_tokenize(vocab, text, length, &tokens, capacity, special, true)
        }
        guard count >= 0 else { throw EngineError.tokenizeFailed }
        return Array(tokens.prefix(Int(count)))
    }

    private func piece(_ token: llama_token) -> [UInt8] {
        guard let vocab else { return [] }
        var capacity: Int32 = 64
        var buffer = [CChar](repeating: 0, count: Int(capacity))
        var count = llama_token_to_piece(vocab, token, &buffer, capacity, 0, false)
        if count < 0 {
            capacity = -count
            buffer = [CChar](repeating: 0, count: Int(capacity))
            count = llama_token_to_piece(vocab, token, &buffer, capacity, 0, false)
        }
        return buffer.prefix(Int(max(count, 0))).map { UInt8(bitPattern: $0) }
    }
}
