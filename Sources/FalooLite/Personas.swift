import Foundation
import Observation

/// A conversation partner: a fictional person whose sheet goes into the model's instructions.
/// Sheets are not part of the app; the learner imports them from a file.
struct Persona: Codable, Identifiable, Hashable {
    let id: String
    /// The name as a woman and as a man; the same name when it suits both.
    let woman: String
    let man: String
    /// One line for the picker, such as "Tour guide in Antananarivo, 32".
    let summary: String
    /// Written to the partner in the second person. `{name}` and `{gender}` ("woman" or "man") are filled in.
    let sheet: String

    /// `gender` is 0 for a woman and 1 for a man, as for the voice.
    func name(gender: Int) -> String {
        gender == 1 ? man : woman
    }

    func instructions(gender: Int) -> String {
        sheet
            .replacingOccurrences(of: "{name}", with: name(gender: gender))
            .replacingOccurrences(of: "{gender}", with: gender == 1 ? "man" : "woman")
    }
}

struct PersonaFile: Codable {
    static let schema = "faloo-lite-personas-v1"

    let schema: String
    let personas: [Persona]
}

enum PersonaError: LocalizedError {
    case wrongSchema(String)
    case empty

    var errorDescription: String? {
        switch self {
        case .wrongSchema(let schema): return "This file is \"\(schema)\", not a persona file (\(PersonaFile.schema))"
        case .empty: return "The file has no personas"
        }
    }
}

/// The imported persona sheets, kept in Application Support.
@MainActor
@Observable
final class PersonaStore {
    private(set) var personas: [Persona] = []
    private(set) var error: String?
    private(set) var importedAt: Date?
    private let file: URL

    init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let folder = support.appendingPathComponent("Personas", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        file = folder.appendingPathComponent("personas.json")
        if let data = try? Data(contentsOf: file), let decoded = try? Self.decode(data) {
            personas = decoded.personas
            importedAt = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        }
    }

    func persona(id: String?) -> Persona? {
        guard let id else { return nil }
        return personas.first { $0.id == id }
    }

    /// Replaces the sheets with those in `source`, after checking that it is a persona file.
    func importFile(from source: URL) {
        let access = source.startAccessingSecurityScopedResource()
        defer { if access { source.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: source)
            let decoded = try Self.decode(data)
            try data.write(to: file, options: .atomic)
            personas = decoded.personas
            importedAt = .now
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    private static func decode(_ data: Data) throws -> PersonaFile {
        let decoded = try JSONDecoder().decode(PersonaFile.self, from: data)
        guard decoded.schema == PersonaFile.schema else { throw PersonaError.wrongSchema(decoded.schema) }
        guard !decoded.personas.isEmpty else { throw PersonaError.empty }
        return decoded
    }
}
