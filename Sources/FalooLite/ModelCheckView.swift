import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct ModelCheckView: View {
    let store: ModelStore
    @Bindable var check: ModelCheck
    var onDismiss: (() -> Void)? = nil
    @State private var selected: String?
    @State private var importing = false
    @State private var copied = false
    @State private var editing: UUID?
    @State private var importError: String?

    /// The person talking, chosen from the profiles on this phone.
    private var talkingAs: Binding<UUID?> {
        Binding(get: { check.profiles.currentID }, set: { check.profiles.currentID = $0 })
    }

    var body: some View {
        NavigationStack {
            Form {
                if let interrupted = check.interrupted {
                    Section {
                        Text("Lite closed unexpectedly last time, during: \(interrupted). iOS usually does this when an app uses too much memory.")
                            .font(.callout)
                    }
                }

                Section {
                    ForEach(store.languageItems) { item in
                        ModelRow(item: item, store: store, check: check, selected: currentSelection == item.fileName)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                if item.state == .ready && !check.busy && !check.isLoaded { selected = item.fileName }
                            }
                            .swipeActions {
                                if item.state == .ready && check.loadedFile != item.fileName {
                                    Button("Delete", role: .destructive) {
                                        if selected == item.fileName { selected = nil }
                                        store.delete(item.fileName)
                                    }
                                }
                            }
                    }
                    Button("Import a model file…") { importing = true }
                        .disabled(check.busy)
                    if let importError {
                        Text(importError)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                } header: {
                    Text("Models")
                } footer: {
                    Text("Each language model is about 3 GB. Use Wi-Fi and keep Lite open until a download finishes.")
                }

                Section {
                    Picker("Talking as", selection: talkingAs) {
                        Text("Nobody in particular").tag(UUID?.none)
                        ForEach(check.profiles.profiles) { profile in
                            Text(profile.displayName).tag(UUID?.some(profile.id))
                        }
                    }
                    .disabled(check.busy)
                    if let current = check.profiles.current {
                        Button("Edit \(current.displayName)") { editing = current.id }
                    }
                    Button("Add a person") {
                        let id = check.profiles.add()
                        check.profiles.currentID = id
                        editing = id
                    }
                    .disabled(check.busy)
                } header: {
                    Text("You")
                } footer: {
                    Text("Profiles stay on this phone. With one chosen, the partner knows who it is talking with, and when a conversation ends it notes what to remember for next time. Each partner remembers only its own conversations.")
                }

                Section {
                    Picker("Partner", selection: $check.personaID) {
                        Text("No persona").tag(String?.none)
                        ForEach(check.personas.personas) { persona in
                            Text(persona.name(gender: check.voiceIndex)).tag(String?.some(persona.id))
                        }
                    }
                    Picker("Woman or man", selection: $check.voiceIndex) {
                        ForEach(Voice.names.indices, id: \.self) { index in
                            Text(Voice.names[index]).tag(index)
                        }
                    }
                    .pickerStyle(.segmented)
                    if let persona = check.persona {
                        Text(persona.summary)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    Button("Import persona sheets…") { importing = true }
                    if let problem = check.personas.error {
                        Text(problem).foregroundStyle(.red)
                    }
                } header: {
                    Text("Partner")
                } footer: {
                    Text(check.personas.personas.isEmpty
                         ? "Persona sheets are a private file (faloo-lite-personas-v1). Import it to talk with a particular person. The voice follows woman or man."
                         : "Changing the partner starts a new conversation. The voice follows woman or man.")
                }

                Section {
                    if check.lexicon.isLoaded {
                        LabeledContent("Loaded", value: check.lexicon.lexiconName ?? "Imported lexicon")
                        LabeledContent("Entries", value: "\(check.lexicon.entryCount)")
                        Button("Clear lexicon", role: .destructive) { check.lexicon.clear() }
                    }
                    Button("Import offline lexicon…") { importing = true }
                    if let problem = check.lexicon.error {
                        Text(problem).foregroundStyle(.red)
                    }
                } header: {
                    Text("Offline lookup")
                } footer: {
                    Text("Import a private lexicon file (faloo-lite-lexicon-v1) to enable tap-word glosses and pronunciation notes while talking.")
                }

                Section {
                    ForEach(store.speechItems) { item in
                        ModelRow(item: item, store: store, check: check, selected: false)
                            .swipeActions {
                                if item.state == .ready && !speechLoaded(item) {
                                    Button("Delete", role: .destructive) { store.delete(item.fileName) }
                                }
                            }
                    }
                    Picker("Talking", selection: $check.talkMode) {
                        ForEach(ModelCheck.TalkMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    if check.talkMode == .pause {
                        VStack(alignment: .leading) {
                            LabeledContent("Pause that sends", value: String(format: "%.1f s", check.pauseSeconds))
                            Slider(value: $check.pauseSeconds, in: 0.6...2.5, step: 0.1)
                        }
                        Toggle("Listen again after each reply", isOn: $check.keepListening)
                        Toggle("Talk over the voice", isOn: $check.talkOverVoice)
                    }
                    Toggle("Short spoken replies", isOn: $check.conciseReplies)
                    Toggle("Check what was heard before sending", isOn: $check.reviewBeforeSending)
                    Toggle("Read replies aloud", isOn: $check.speakReplies)
                    VStack(alignment: .leading) {
                        LabeledContent("Speaking speed", value: String(format: "%.1f", check.voiceSpeed))
                        Slider(value: $check.voiceSpeed, in: 1.0...2.2, step: 0.1)
                    }
                    if check.voiceLoaded || check.recogniserLoaded {
                        LabeledContent("Loaded", value: [check.recogniserLoaded ? "recogniser" : nil, check.voiceLoaded ? "voice" : nil]
                            .compactMap { $0 }.joined(separator: " and "))
                        Button("Unload speech") { Task { await check.unloadSpeech() } }
                            .disabled(check.busy || check.listening)
                    } else {
                        Button("Load speech") {
                            Task { await check.loadSpeech(recogniserFile: speechFile(ModelCatalog.recogniser), voiceFile: speechFile(ModelCatalog.voice)) }
                        }
                        .disabled(check.speechActivity != nil
                                  || (speechFile(ModelCatalog.recogniser) == nil && speechFile(ModelCatalog.voice) == nil))
                    }
                    if let activity = check.speechActivity {
                        HStack(spacing: 12) {
                            ProgressView()
                            Text(activity).foregroundStyle(.secondary)
                        }
                    }
                    if let problem = check.speechError {
                        Text(problem).foregroundStyle(.red)
                    }
                } header: {
                    Text("Speech")
                } footer: {
                    Text("A longer pause suits slower speech: Lite waits that long before sending. Talking over the voice keeps the microphone on while the partner speaks, with the phone's echo cancellation; if you start speaking, the voice stops. Speed 1.0 is the voice's own pace, slower than everyday speech. Speech recognition: malagasy-stt-300m (Apache-2.0), based on Omnilingual ASR by Meta. Malagasy voices trained on the Afrivoice Malagasy dataset by Digital Umuganda (CC BY 4.0), with modifications (resampling, filtering, alignment, machine-labelled transcripts). Text-to-speech based on tiny-voca (Apache-2.0).")
                }

                Section("Run") {
                    Toggle("Use the GPU", isOn: $check.useGPU)
                        .disabled(check.isLoaded || check.busy)
                    if let file = check.loadedFile {
                        LabeledContent("Loaded", value: title(for: file))
                        if let report = check.loadReport {
                            LabeledContent("Took", value: String(format: "%.1f s", report.milliseconds / 1000))
                        }
                        Button("Unload") { Task { await check.unload() } }
                            .disabled(check.busy)
                    } else {
                        Button(loadLabel) {
                            guard let file = currentSelection else { return }
                            Task { await check.load(fileName: file, url: store.url(for: file), sha256: store.sha256(for: file)) }
                        }
                        .disabled(currentSelection == nil || check.busy)
                    }
                    if let activity = check.activity {
                        HStack(spacing: 12) {
                            ProgressView()
                            Text(activity).foregroundStyle(.secondary)
                        }
                    }
                    if let error = check.error {
                        Text(error).foregroundStyle(.red)
                    }
                }

                Section("Memory") {
                    LabeledContent("Lite may use", value: formatBytes(check.limitAtLaunch))
                    LabeledContent("In use now", value: formatBytes(check.footprint))
                    LabeledContent("Still free", value: formatBytes(check.available))
                }

                Section {
                    Button("Run the speed test") { Task { await check.runBench() } }
                        .disabled(!check.isLoaded || check.busy)
                    if let bench = check.bench {
                        LabeledContent("First word after", value: String(format: "%.1f s", bench.firstTokenMilliseconds / 1000))
                        LabeledContent("Reading", value: String(format: "%.0f tokens/s", bench.prefillPerSecond))
                        LabeledContent("Speaking", value: String(format: "%.1f tokens/s", bench.generationPerSecond))
                        LabeledContent("Most memory used", value: formatBytes(bench.peakFootprint))
                    }
                } header: {
                    Text("Speed")
                } footer: {
                    Text("Reads a prompt of 1,024 tokens, about the size of a real turn, then writes 64.")
                }

                Section {
                    NavigationLink("Debug chat log") { ChatView(store: store, check: check) }
                        .disabled(!check.isLoaded)
                    NavigationLink("Audio record probe") { VoiceView() }
                } header: {
                    Text("Test tools")
                }

                Section {
                    Button(copied ? "Copied" : "Copy the results") {
                        UIPasteboard.general.string = check.resultsJSON()
                        copied = true
                        Task {
                            try? await Task.sleep(for: .seconds(2))
                            copied = false
                        }
                    }
                } footer: {
                    Text("Copies the measurement summary as JSON.")
                }
            }
            .navigationTitle("Lab")
            .toolbar {
                if let onDismiss {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Done", action: onDismiss)
                    }
                }
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.data]) { result in
                guard case .success(let url) = result else { return }
                importError = nil
                let ext = url.pathExtension.lowercased()
                // One importer for models, persona sheets, and offline lexicons.
                if ext == "json" {
                    importError = check.importJSON(from: url)
                } else if ext == "gguf" {
                    Task { await store.importFile(from: url) }
                } else {
                    importError = "Choose a .gguf language model, persona sheet (.json), or lexicon (.json)."
                }
            }
            .navigationDestination(item: $editing) { id in
                ProfileView(check: check, id: id)
            }
            .onChange(of: check.personaID) { check.partnerChanged() }
            .onChange(of: check.voiceIndex) { check.partnerChanged() }
            .onChange(of: check.profiles.currentID) { check.partnerChanged() }
            .onChange(of: check.talkOverVoice) { check.saveSettings() }
            .onChange(of: check.speakReplies) { check.saveSettings() }
            .onChange(of: check.voiceSpeed) { check.saveSettings() }
            .onChange(of: check.talkMode) { check.saveSettings() }
            .onChange(of: check.pauseSeconds) { check.saveSettings() }
            .onChange(of: check.keepListening) { check.saveSettings() }
            .onChange(of: check.reviewBeforeSending) { check.saveSettings() }
            .onChange(of: check.conciseReplies) { check.saveSettings() }
            .task {
                while !Task.isCancelled {
                    check.refreshMemory()
                    try? await Task.sleep(for: .seconds(1))
                }
            }
        }
    }

    private func speechFile(_ entry: CatalogEntry) -> URL? {
        store.isReady(entry) ? store.url(for: entry.fileName) : nil
    }

    private func speechLoaded(_ item: ModelStore.Item) -> Bool {
        item.entry?.kind == .voice ? check.voiceLoaded : check.recogniserLoaded
    }

    /// The chosen model, or the first one that is ready.
    private var currentSelection: String? {
        let ready = store.languageItems.filter { $0.state == .ready }.map(\.fileName)
        if let selected, ready.contains(selected) { return selected }
        return ready.first
    }

    private var loadLabel: String {
        guard let file = currentSelection else { return "Load a model" }
        return "Load " + title(for: file)
    }

    private func title(for file: String) -> String {
        store.items.first { $0.fileName == file }?.title ?? file
    }
}

private struct ModelRow: View {
    let item: ModelStore.Item
    let store: ModelStore
    let check: ModelCheck
    let selected: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(item.title)
                Text(item.detail)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                status
            }
            Spacer(minLength: 8)
            control
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder private var status: some View {
        switch item.state {
        case .downloading(let fraction):
            ProgressView(value: fraction)
            Text(String(format: "%.0f%% of %@", fraction * 100, size))
                .font(.caption)
                .foregroundStyle(.secondary)
        case .checking:
            Text("Checking the file…").font(.caption).foregroundStyle(.secondary)
        case .unchecked:
            Text("Downloaded but not checked yet").font(.caption).foregroundStyle(.secondary)
        case .failed(let reason):
            Text(reason).font(.caption).foregroundStyle(.red)
        case .absent, .ready:
            EmptyView()
        }
    }

    @ViewBuilder private var control: some View {
        switch item.state {
        case .absent, .failed:
            if let entry = item.entry {
                Button("Get \(size)") { store.download(entry) }
                    .buttonStyle(.borderless)
                    .disabled(check.busy)
            }
        case .downloading:
            if let entry = item.entry {
                Button("Cancel") { store.cancelDownload(entry) }
                    .buttonStyle(.borderless)
            }
        case .unchecked:
            if let entry = item.entry {
                Button("Check") { Task { await store.check(entry) } }
                    .buttonStyle(.borderless)
            }
        case .checking:
            ProgressView()
        case .ready:
            if check.loadedFile == item.fileName || (selected && !check.isLoaded) {
                Image(systemName: "checkmark")
                    .foregroundStyle(.tint)
                    .accessibilityLabel("Chosen")
            }
        }
    }

    private var size: String {
        formatBytes(UInt64(item.entry?.bytes ?? 0))
    }
}
