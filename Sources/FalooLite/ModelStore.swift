import Foundation
import Observation
import UIKit

/// A model file the app can download, pinned to one revision and checked by SHA-256.
struct CatalogEntry: Hashable {
    enum Kind: Hashable { case language, recogniser, voice }

    let kind: Kind
    let fileName: String
    let title: String
    let detail: String
    let url: URL
    let bytes: Int64
    let sha256: String
}

enum ModelCatalog {
    private static let base = "https://huggingface.co/mradermacher/AfriqueQwen3.5-4B-Instruct-v1-GGUF/resolve/816992689df26003073b4353eb6370cd95ebb27f/"

    private static let recogniserBase = "https://huggingface.co/darioooooo0o/malagasy-stt-300m/resolve/1ee8fa40833cced437ec20250db879f0392e9910/"
    private static let voiceBase = "https://huggingface.co/darioooooo0o/malagasy-tts-mgvoca/resolve/9474e447c0a9b63b44fea19e833f2999038738bf/"

    static let recogniser = CatalogEntry(
        kind: .recogniser,
        fileName: "malagasy-stt-300m.int8.onnx",
        title: "Speech recogniser",
        detail: "Writes down what you say in Malagasy (malagasy-stt-300m).",
        url: URL(string: recogniserBase + "onnx/model.int8.onnx")!,
        bytes: 370_379_730,
        sha256: "4a7c37d14eb04f51d8a4d55567388c294309334276d9dd5347fd9bed9cf36bd4")

    static let voice = CatalogEntry(
        kind: .voice,
        fileName: "mgvoca.onnx",
        title: "Voice",
        detail: "Speaks the replies, as a woman or a man (MGVoca).",
        url: URL(string: voiceBase + "onnx/mgvoca.onnx")!,
        bytes: 21_356_577,
        sha256: "9afe452f6f558a6defd92f405054436f698d99ef7a759853f56e9985004a5af0")

    static let entries: [CatalogEntry] = [
        CatalogEntry(
            kind: .language,
            fileName: "AfriqueQwen3.5-4B-Instruct-v1.Q4_K_M.gguf",
            title: "AfriqueQwen3.5 4B, 4-bit",
            detail: "McGill's instruction model, which speaks Malagasy. Same base and size as the model Lite will use.",
            url: URL(string: base + "AfriqueQwen3.5-4B-Instruct-v1.Q4_K_M.gguf")!,
            bytes: 3_066_385_696,
            sha256: "951914fb9e2924867bc64ab4675cbd3891a674876fffff8a220ebbf06657c8fe"),
        CatalogEntry(
            kind: .language,
            fileName: "AfriqueQwen3.5-4B-Instruct-v1.Q3_K_M.gguf",
            title: "AfriqueQwen3.5 4B, 3-bit",
            detail: "The same model, smaller, in case the 4-bit copy needs too much memory.",
            url: URL(string: base + "AfriqueQwen3.5-4B-Instruct-v1.Q3_K_M.gguf")!,
            bytes: 2_535_216_416,
            sha256: "688e5bf58e8a99625f6180dd1817d670b0a66b31d2314098fd42e75602693f5b"),
        recogniser,
        voice,
    ]
}

/// The model files on the phone: downloads from the catalogue and files the learner imports.
@MainActor
@Observable
final class ModelStore {
    enum State: Equatable {
        case absent
        case downloading(Double)
        case unchecked
        case checking
        case ready
        case failed(String)
    }

    struct Item: Identifiable {
        var id: String { fileName }
        let fileName: String
        let title: String
        let detail: String
        let entry: CatalogEntry?
        let state: State
    }

    let directory: URL
    private(set) var states: [String: State] = [:]
    private(set) var imported: [String] = []
    private var downloads: [String: Downloader] = [:]
    private let defaults = UserDefaults.standard

    init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        var directory = support.appendingPathComponent("Models", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? directory.setResourceValues(values)
        self.directory = directory

        let files = (try? FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false))) ?? []
        for entry in ModelCatalog.entries {
            if !files.contains(entry.fileName) {
                states[entry.fileName] = .absent
            } else {
                states[entry.fileName] = defaults.string(forKey: "verified." + entry.fileName) == entry.sha256 ? .ready : .unchecked
            }
        }
        let known = Set(ModelCatalog.entries.map(\.fileName))
        for file in files.sorted() where file.lowercased().hasSuffix(".gguf") && !known.contains(file) {
            imported.append(file)
            states[file] = .ready
        }
    }

    /// Language models: the catalogue's and the learner's own.
    var languageItems: [Item] {
        items.filter { $0.entry == nil || $0.entry?.kind == .language }
    }

    var speechItems: [Item] {
        items.filter { $0.entry != nil && $0.entry?.kind != .language }
    }

    func isReady(_ entry: CatalogEntry) -> Bool {
        states[entry.fileName] == .ready
    }

    var items: [Item] {
        let catalogue = ModelCatalog.entries.map { entry in
            Item(fileName: entry.fileName, title: entry.title, detail: entry.detail, entry: entry,
                 state: states[entry.fileName] ?? .absent)
        }
        let files = imported.map { file in
            Item(fileName: file, title: file, detail: importedDetail(file), entry: nil, state: states[file] ?? .absent)
        }
        return catalogue + files
    }

    func url(for fileName: String) -> URL {
        directory.appendingPathComponent(fileName)
    }

    func sha256(for fileName: String) -> String? {
        if let entry = ModelCatalog.entries.first(where: { $0.fileName == fileName }) { return entry.sha256 }
        return defaults.string(forKey: "sha256." + fileName)
    }

    private func importedDetail(_ file: String) -> String {
        guard let digest = defaults.string(forKey: "sha256." + file) else { return "Imported" }
        return "Imported. SHA-256 begins " + digest.prefix(12)
    }

    // MARK: Downloads

    func download(_ entry: CatalogEntry) {
        let free = (try? directory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage ?? 0
        guard free > entry.bytes + 500_000_000 else {
            states[entry.fileName] = .failed("Not enough free space on this iPhone")
            return
        }
        let downloader = downloads[entry.fileName] ?? Downloader(destination: url(for: entry.fileName))
        downloads[entry.fileName] = downloader
        downloader.onProgress = { [weak self] done, total in
            MainActor.assumeIsolated {
                let expected = total > 0 ? total : entry.bytes
                self?.states[entry.fileName] = .downloading(Double(done) / Double(expected))
            }
        }
        downloader.onFinish = { [weak self] error in
            MainActor.assumeIsolated {
                guard let self else { return }
                if let error {
                    if (error as? URLError)?.code == .cancelled {
                        self.states[entry.fileName] = .absent
                    } else {
                        self.states[entry.fileName] = .failed(error.localizedDescription)
                    }
                } else {
                    Task { await self.check(entry) }
                }
                self.keepAwakeWhileDownloading()
            }
        }
        states[entry.fileName] = .downloading(0)
        downloader.start(url: entry.url)
        keepAwakeWhileDownloading()
    }

    func cancelDownload(_ entry: CatalogEntry) {
        downloads[entry.fileName]?.cancel()
    }

    func check(_ entry: CatalogEntry) async {
        states[entry.fileName] = .checking
        let file = url(for: entry.fileName)
        let digest = try? await Task.detached(priority: .userInitiated) { try sha256Hex(of: file) }.value
        if digest == entry.sha256 {
            defaults.set(entry.sha256, forKey: "verified." + entry.fileName)
            states[entry.fileName] = .ready
        } else {
            try? FileManager.default.removeItem(at: file)
            defaults.removeObject(forKey: "verified." + entry.fileName)
            states[entry.fileName] = .failed("The file did not match its checksum, so it was removed")
        }
    }

    private func keepAwakeWhileDownloading() {
        UIApplication.shared.isIdleTimerDisabled = states.values.contains {
            if case .downloading = $0 { return true }
            return false
        }
    }

    // MARK: Imports and deletion

    func importFile(from source: URL) async {
        let name = source.lastPathComponent
        guard name.lowercased().hasSuffix(".gguf") else { return }
        let destination = url(for: name)
        if !imported.contains(name) && !ModelCatalog.entries.contains(where: { $0.fileName == name }) {
            imported.append(name)
        }
        states[name] = .checking
        let access = source.startAccessingSecurityScopedResource()
        defer { if access { source.stopAccessingSecurityScopedResource() } }
        do {
            let digest = try await Task.detached(priority: .userInitiated) {
                if FileManager.default.fileExists(atPath: destination.path(percentEncoded: false)) {
                    try FileManager.default.removeItem(at: destination)
                }
                try FileManager.default.copyItem(at: source, to: destination)
                return try sha256Hex(of: destination)
            }.value
            defaults.set(digest, forKey: "sha256." + name)
            states[name] = .ready
        } catch {
            states[name] = .failed(error.localizedDescription)
        }
    }

    func delete(_ fileName: String) {
        try? FileManager.default.removeItem(at: url(for: fileName))
        defaults.removeObject(forKey: "verified." + fileName)
        defaults.removeObject(forKey: "sha256." + fileName)
        imported.removeAll { $0 == fileName }
        states[fileName] = ModelCatalog.entries.contains { $0.fileName == fileName } ? .absent : nil
    }
}

/// One download, delivered on the main queue. A finished file is moved to its destination before
/// the delegate returns, because URLSession deletes the temporary file afterwards.
final class Downloader: NSObject, URLSessionDownloadDelegate {
    var onProgress: ((Int64, Int64) -> Void)?
    var onFinish: ((Error?) -> Void)?

    private let destination: URL
    private var session: URLSession?
    private var task: URLSessionDownloadTask?
    private var resumeData: Data?
    private var moveError: Error?

    init(destination: URL) {
        self.destination = destination
        super.init()
    }

    func start(url: URL) {
        let session = self.session ?? URLSession(configuration: .default, delegate: self, delegateQueue: .main)
        self.session = session
        moveError = nil
        if let resumeData {
            task = session.downloadTask(withResumeData: resumeData)
        } else {
            task = session.downloadTask(with: url)
        }
        resumeData = nil
        task?.resume()
    }

    func cancel() {
        task?.cancel()
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        onProgress?(totalBytesWritten, totalBytesExpectedToWrite)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        if let response = downloadTask.response as? HTTPURLResponse, !(200..<300).contains(response.statusCode) {
            moveError = DownloadError.status(response.statusCode)
            return
        }
        do {
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: location, to: destination)
        } catch {
            moveError = error
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            resumeData = (error as NSError).userInfo[NSURLSessionDownloadTaskResumeData] as? Data
            onFinish?(error)
        } else {
            onFinish?(moveError)
        }
    }
}

enum DownloadError: LocalizedError {
    case status(Int)

    var errorDescription: String? {
        switch self {
        case .status(let code): return "The server answered with status \(code)"
        }
    }
}
