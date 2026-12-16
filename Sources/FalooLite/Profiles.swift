import Foundation
import Observation

/// Something the partner remembers from an earlier conversation, noted by the model when it ended.
struct Memory: Codable, Identifiable, Hashable {
    var id = UUID()
    var date: Date
    /// The persona it was noted with ("none" without one): each partner remembers only its own conversations.
    var partner: String
    /// 0 for a woman, 1 for a man; nil on older notes saved before gender was recorded.
    var gender: Int? = nil
    var text: String
}

/// A person who talks with the partner on this phone. Profiles stay on the phone.
struct Profile: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    /// A native speaker is talked with as a fellow native, without simplifying.
    var native = false
    var languages = ""
    var interests = ""
    var memories: [Memory] = []

    var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    var displayName: String { trimmedName.isEmpty ? "Unnamed" : trimmedName }

    /// What the partner is told about this person, and what it remembers of them, for one persona.
    func description(partner: String) -> String {
        let who = trimmedName.isEmpty ? "this person" : trimmedName
        var text = "You are talking with \(who). "
        text += native
            ? "\(who) is a native speaker of Malagasy: talk with them as with any Malagasy friend, without simplifying."
            : "\(who) is learning Malagasy."
        let spoken = languages.trimmingCharacters(in: .whitespacesAndNewlines)
        if !spoken.isEmpty { text += " They speak \(spoken)." }
        let liked = interests.trimmingCharacters(in: .whitespacesAndNewlines)
        if !liked.isEmpty { text += " They are interested in \(liked)." }
        let remembered = memories.filter { $0.partner == partner }.suffix(ProfileStore.recalled)
        if !remembered.isEmpty {
            text += "\nWhat you remember from earlier conversations with them:"
            for memory in remembered { text += "\n- " + memory.text }
        }
        return text
    }
}

/// A conversation not yet noted in its person's memories. It is kept on disk after each reply, so that
/// a conversation the app closed on is still noted when the model is next loaded.
struct PendingConversation: Codable {
    var profile: UUID
    var partner: String
    var gender: Int? = nil
    var system: String
    var turns: [ChatTurn]
}

/// The profiles on this phone, kept in Application Support and saved on every change.
@MainActor
@Observable
final class ProfileStore {
    /// Memories put into each prompt: the newest.
    nonisolated static let recalled = 5
    /// Memories kept for each partner.
    nonisolated static let kept = 12

    var profiles: [Profile] = [] {
        didSet { save() }
    }
    var currentID: UUID? {
        didSet { UserDefaults.standard.set(currentID?.uuidString, forKey: "profile.current") }
    }
    /// The conversation still to be noted, if any.
    var pending: PendingConversation? {
        didSet { savePending() }
    }
    private let file: URL
    private let pendingFile: URL

    init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let folder = support.appendingPathComponent("Profiles", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        file = folder.appendingPathComponent("profiles.json")
        pendingFile = folder.appendingPathComponent("pending.json")
        if let data = try? Data(contentsOf: file), let decoded = try? JSONDecoder().decode([Profile].self, from: data) {
            profiles = decoded
        }
        if let data = try? Data(contentsOf: pendingFile),
           let decoded = try? JSONDecoder().decode(PendingConversation.self, from: data) {
            pending = decoded
        }
        if let saved = UserDefaults.standard.string(forKey: "profile.current"), let id = UUID(uuidString: saved),
           profiles.contains(where: { $0.id == id }) {
            currentID = id
        }
    }

    var current: Profile? { profile(id: currentID) }

    /// Adds a profile and returns its id.
    @discardableResult
    func add() -> UUID {
        let profile = Profile(name: "")
        profiles.append(profile)
        return profile.id
    }

    func delete(_ id: UUID) {
        if currentID == id { currentID = nil }
        if pending?.profile == id { pending = nil }
        profiles.removeAll { $0.id == id }
    }

    func profile(id: UUID?) -> Profile? {
        profiles.first { $0.id == id }
    }

    func remember(_ text: String, partner: String, gender: Int?, for id: UUID) {
        guard let index = profiles.firstIndex(where: { $0.id == id }) else { return }
        var profile = profiles[index]
        profile.memories.append(Memory(date: .now, partner: partner, gender: gender, text: text))
        let own = profile.memories.filter { $0.partner == partner }
        if own.count > Self.kept {
            let dropped = Set(own.prefix(own.count - Self.kept).map(\.id))
            profile.memories.removeAll { dropped.contains($0.id) }
        }
        profiles[index] = profile
    }

    func forget(_ memory: Memory.ID, in id: UUID) {
        guard let index = profiles.firstIndex(where: { $0.id == id }) else { return }
        profiles[index].memories.removeAll { $0.id == memory }
    }

    func forgetAll(in id: UUID) {
        guard let index = profiles.firstIndex(where: { $0.id == id }) else { return }
        profiles[index].memories = []
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(profiles) else { return }
        try? data.write(to: file, options: [.atomic, .completeFileProtection])
    }

    private func savePending() {
        guard let pending, let data = try? JSONEncoder().encode(pending) else {
            try? FileManager.default.removeItem(at: pendingFile)
            return
        }
        try? data.write(to: pendingFile, options: [.atomic, .completeFileProtection])
    }
}
