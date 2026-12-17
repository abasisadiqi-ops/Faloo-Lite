import Foundation
import Observation

/// One dictionary or pronunciation entry loaded from a private `faloo-lite-lexicon-v1` file.
struct LexiconEntry: Codable, Hashable, Identifiable {
    var id: String { word }
    let word: String
    let pos: String?
    let ipa: String?
    let stress: String?
    let gloss: String?
    let note: String?
}

/// Container format for private offline lexicons imported via Files.
/// The app code stays language-agnostic: optional affix lists come from the imported file itself.
struct LexiconFile: Codable {
    static let schema = "faloo-lite-lexicon-v1"

    let schema: String
    let language: String?
    let name: String?
    let generated_at: String?
    let prefixes: [String]?
    let suffixes: [String]?
    let entries: [LexiconEntry]
}

/// The result of looking up a tapped word on-device.
struct LookupResult: Equatable {
    let queried: String
    let entry: LexiconEntry
    /// Nil for an exact match; otherwise describes how the entry was reached (e.g. "phrase" or "root").
    let matchedVia: String?
}

enum LexiconError: LocalizedError {
    case wrongSchema(String)
    case empty

    var errorDescription: String? {
        switch self {
        case .wrongSchema(let schema):
            return "This file is \"\(schema)\", not a lexicon file (\(LexiconFile.schema))"
        case .empty:
            return "The lexicon file has no entries"
        }
    }
}

/// Offline, language-agnostic word lookup stored in Application Support.
/// Lexicon data never ships inside the public app repository.
@MainActor
@Observable
final class LookupStore {
    private(set) var lexiconName: String?
    private(set) var languageCode: String?
    private(set) var entryCount = 0
    private(set) var error: String?
    private(set) var importedAt: Date?

    @ObservationIgnored private var index: [String: LexiconEntry] = [:]
    @ObservationIgnored private var prefixes: [String] = []
    @ObservationIgnored private var suffixes: [String] = []
    private let file: URL

    var isLoaded: Bool { entryCount > 0 }

    init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let folder = support.appendingPathComponent("Lexicon", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        file = folder.appendingPathComponent("lexicon.json")
        if let data = try? Data(contentsOf: file), let decoded = try? Self.decode(data) {
            apply(decoded)
            importedAt = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        }
    }

    /// Replaces the local lexicon with `source`, after verifying its schema.
    func importFile(from source: URL) {
        let access = source.startAccessingSecurityScopedResource()
        defer { if access { source.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: source)
            let decoded = try Self.decode(data)
            try data.write(to: file, options: [.atomic, .completeFileProtection])
            apply(decoded)
            importedAt = .now
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    func clear() {
        try? FileManager.default.removeItem(at: file)
        index = [:]
        prefixes = []
        suffixes = []
        lexiconName = nil
        languageCode = nil
        entryCount = 0
        importedAt = nil
        error = nil
    }

    /// Fast check used to show subtle underlines on words the offline lexicon knows.
    func knows(_ rawWord: String, nextWord: String? = nil) -> Bool {
        lookup(rawWord, nextWord: nextWord) != nil
    }

    /// Looks up a tapped word (checking optional 2-word phrase, exact match, hyphen/apostrophe parts,
    /// and language-supplied prefix/suffix stripping).
    func lookup(_ rawWord: String, nextWord: String? = nil) -> LookupResult? {
        guard entryCount > 0 else { return nil }
        let key = Self.normalize(rawWord)
        guard !key.isEmpty else { return nil }

        // 1. Optional 2-word phrase match (e.g. greetings or set expressions).
        if let nextWord {
            let nextKey = Self.normalize(nextWord)
            if !nextKey.isEmpty, let phrase = index["\(key) \(nextKey)"] {
                return LookupResult(queried: "\(key) \(nextKey)", entry: phrase, matchedVia: "phrase")
            }
        }

        // 2. Exact match.
        if let exact = index[key] {
            return LookupResult(queried: key, entry: exact, matchedVia: nil)
        }

        // 3. Hyphenated parts (try right-hand stem first, then left-hand stem).
        if key.contains("-") {
            let parts = key.split(separator: "-").map(String.init)
            if let last = parts.last, last.count >= 3, let hit = index[last] {
                return LookupResult(queried: key, entry: hit, matchedVia: "root")
            }
            if let first = parts.first, first.count >= 3, let hit = index[first] {
                return LookupResult(queried: key, entry: hit, matchedVia: "root")
            }
        }

        // 4. Apostrophe-linked clitics or contractions.
        if key.contains("'") {
            let parts = key.split(separator: "'").map(String.init)
            if let first = parts.first, first.count >= 3, let hit = index[first] {
                return LookupResult(queried: key, entry: hit, matchedVia: "root")
            }
            if let last = parts.last, last.count >= 3, let hit = index[last] {
                return LookupResult(queried: key, entry: hit, matchedVia: "root")
            }
        }

        // 5. Language-supplied suffix stripping.
        for suffix in suffixes where key.hasSuffix(suffix) {
            let stem = String(key.dropLast(suffix.count))
            if stem.count >= 3, let hit = index[stem] {
                return LookupResult(queried: key, entry: hit, matchedVia: "root")
            }
        }

        // 6. Language-supplied prefix stripping (and combined prefix + suffix).
        for prefix in prefixes where key.hasPrefix(prefix) {
            let stem = String(key.dropFirst(prefix.count))
            if stem.count >= 3, let hit = index[stem] {
                return LookupResult(queried: key, entry: hit, matchedVia: "root")
            }
            for suffix in suffixes where stem.hasSuffix(suffix) {
                let inner = String(stem.dropLast(suffix.count))
                if inner.count >= 3, let hit = index[inner] {
                    return LookupResult(queried: key, entry: hit, matchedVia: "root")
                }
            }
        }

        return nil
    }

    private func apply(_ file: LexiconFile) {
        var table: [String: LexiconEntry] = [:]
        table.reserveCapacity(file.entries.count)
        for entry in file.entries {
            let key = Self.normalize(entry.word)
            guard !key.isEmpty else { continue }
            if table[key] == nil {
                table[key] = entry
            }
        }
        index = table
        prefixes = (file.prefixes ?? [])
            .map { Self.normalize($0) }
            .filter { !$0.isEmpty }
            .sorted { $0.count > $1.count }
        suffixes = (file.suffixes ?? [])
            .map { Self.normalize($0) }
            .filter { !$0.isEmpty }
            .sorted { $0.count > $1.count }
        lexiconName = file.name ?? "Imported lexicon"
        languageCode = file.language
        entryCount = table.count
    }

    private static func decode(_ data: Data) throws -> LexiconFile {
        let decoded = try JSONDecoder().decode(LexiconFile.self, from: data)
        guard decoded.schema == LexiconFile.schema else { throw LexiconError.wrongSchema(decoded.schema) }
        guard !decoded.entries.isEmpty else { throw LexiconError.empty }
        return decoded
    }

    /// Normalises a word for lookup: NFC, lowercased, straight apostrophes, outer punctuation stripped.
    nonisolated static func normalize(_ raw: String) -> String {
        let nfc = raw.precomposedStringWithCanonicalMapping
            .lowercased()
            .replacingOccurrences(of: "\u{2019}", with: "'")
            .replacingOccurrences(of: "\u{2018}", with: "'")
            .replacingOccurrences(of: "\u{02BB}", with: "'")
        let scalars = Array(nfc.unicodeScalars)
        var start = 0
        var end = scalars.count
        while start < end, !isWordScalar(scalars[start]) { start += 1 }
        while end > start, !isWordScalar(scalars[end - 1]) { end -= 1 }
        guard start < end else { return "" }
        return String(String.UnicodeScalarView(scalars[start..<end]))
    }

    nonisolated private static func isWordScalar(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
             .nonspacingMark, .spacingMark, .decimalNumber:
            return true
        default:
            return false
        }
    }
}
