import Foundation
import Observation
import UIKit

/// The phone check: loads a model, measures memory and speed, and holds a short text conversation.
@MainActor
@Observable
final class ModelCheck {
    struct Message: Identifiable {
        let id = UUID()
        var fromLearner: Bool
        var text: String
        var stats: ReplyStats?
        var failed = false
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
    private(set) var messages: [Message] = []

    /// Footprint plus available memory when the app started: the most it may use.
    let limitAtLaunch: UInt64
    /// What was running when the app last closed unexpectedly, if anything.
    let interrupted: String?

    private let marker: URL

    init() {
        limitAtLaunch = DeviceMemory.footprint() + DeviceMemory.available()
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        let marker = support.appendingPathComponent("running.txt")
        self.marker = marker
        interrupted = try? String(contentsOf: marker, encoding: .utf8)
        try? FileManager.default.removeItem(at: marker)
        refreshMemory()
    }

    var isLoaded: Bool { loadedFile != nil }

    func refreshMemory() {
        footprint = DeviceMemory.footprint()
        available = DeviceMemory.available()
    }

    /// Written before each step and removed after it, so that a step iOS ends is reported next time.
    private func mark(_ step: String?) {
        if let step {
            try? step.write(to: marker, atomically: true, encoding: .utf8)
        } else {
            try? FileManager.default.removeItem(at: marker)
        }
    }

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

    func send(_ text: String) async {
        let said = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !said.isEmpty, isLoaded, !busy else { return }
        busy = true
        messages.append(Message(fromLearner: true, text: said))
        let turns = messages.map { ChatTurn(fromLearner: $0.fromLearner, text: $0.text) }
        messages.append(Message(fromLearner: false, text: ""))
        let index = messages.count - 1
        mark("Conversation on \(loadedFile ?? "?")")
        for await event in engine.reply(system: Self.system, turns: turns) {
            switch event {
            case .text(let reply):
                messages[index].text = reply
            case .finished(let stats):
                messages[index].stats = stats
                lastReply = stats
            case .failed(let reason):
                messages[index].text = reason
                messages[index].failed = true
            }
        }
        mark(nil)
        busy = false
        refreshMemory()
    }

    func newConversation() {
        guard !busy else { return }
        messages = []
    }

    // MARK: Results

    func resultsJSON() -> String {
        let bundle = Bundle.main.infoDictionary ?? [:]
        var results: [String: Any] = [
            "schema": "faloo-lite-s0-v1",
            "app": "\(bundle["CFBundleShortVersionString"] ?? "?") (\(bundle["CFBundleVersion"] ?? "?"))",
            "device": DeviceMemory.machine,
            "ios": UIDevice.current.systemVersion,
            "physical_memory": DeviceMemory.physical,
            "limit_at_launch": limitAtLaunch,
            "footprint_now": footprint,
            "available_now": available,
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
                "first_token_ms": rounded(lastReply.firstTokenMilliseconds),
                "generated_tokens": lastReply.generatedTokens,
                "tokens_per_s": rounded(lastReply.tokensPerSecond),
            ] as [String: Any]
        }
        guard let data = try? JSONSerialization.data(withJSONObject: results, options: [.prettyPrinted, .sortedKeys]) else {
            return "{}"
        }
        return String(decoding: data, as: UTF8.self)
    }

    private func rounded(_ value: Double) -> Double {
        value.isFinite ? (value * 10).rounded() / 10 : 0
    }
}
