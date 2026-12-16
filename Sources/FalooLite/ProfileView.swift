import SwiftUI

/// One person's profile: who they are, and what each partner remembers of them.
struct ProfileView: View {
    let check: ModelCheck
    let id: UUID
    @State private var confirmForget = false
    @State private var confirmDelete = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Form {
            if let profile = check.profiles.profile(id: id) {
                Section {
                    TextField("Name", text: field(\.name, ""))
                        .textContentType(.givenName)
                    Toggle("Native speaker of Malagasy", isOn: field(\.native, false))
                    TextField("Languages they speak", text: field(\.languages, ""))
                    TextField("Interests", text: field(\.interests, ""), axis: .vertical)
                        .lineLimit(1...4)
                } footer: {
                    Text(profile.native
                         ? "The partner talks with a native speaker as with any Malagasy friend, without simplifying."
                         : "The partner talks with a learner in plain, everyday Malagasy and does not correct them unless asked.")
                }

                Section {
                    if profile.memories.isEmpty {
                        Text("Nothing yet. When a conversation ends, the partner notes what to remember of it here.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(profile.memories.reversed()) { memory in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(memory.text)
                            Text("\(partnerName(memory.partner, gender: memory.gender)) · \(memory.date.formatted(date: .abbreviated, time: .shortened))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .swipeActions {
                            Button("Forget", role: .destructive) { check.profiles.forget(memory.id, in: id) }
                        }
                    }
                    if !profile.memories.isEmpty {
                        Button("Forget everything", role: .destructive) { confirmForget = true }
                    }
                } header: {
                    Text("What the partners remember")
                } footer: {
                    Text("The newest \(ProfileStore.recalled) notes from the chosen partner go into each conversation. Swipe a note to forget it.")
                }

                Section {
                    Button("Delete this person", role: .destructive) { confirmDelete = true }
                        .disabled(check.busy)
                }
            }
        }
        .navigationTitle(check.profiles.profile(id: id)?.displayName ?? "Person")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Forget everything the partners remember of this person?",
                            isPresented: $confirmForget, titleVisibility: .visible) {
            Button("Forget everything", role: .destructive) { check.profiles.forgetAll(in: id) }
        }
        .confirmationDialog("Delete this person and everything remembered of them?",
                            isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                // If this person was talking, the change of profile ends the conversation.
                check.profiles.delete(id)
                dismiss()
            }
        }
    }

    private func partnerName(_ key: String, gender: Int?) -> String {
        check.personas.persona(id: key)?.name(gender: gender ?? check.voiceIndex) ?? "No persona"
    }

    /// A binding to one field of this profile, saved as it changes.
    private func field<Value>(_ keyPath: WritableKeyPath<Profile, Value>, _ fallback: Value) -> Binding<Value> {
        Binding(
            get: { check.profiles.profile(id: id)?[keyPath: keyPath] ?? fallback },
            set: { value in
                guard let index = check.profiles.profiles.firstIndex(where: { $0.id == id }) else { return }
                check.profiles.profiles[index][keyPath: keyPath] = value
            })
    }
}
