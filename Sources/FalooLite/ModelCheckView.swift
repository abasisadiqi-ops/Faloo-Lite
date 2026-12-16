import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct ModelCheckView: View {
    let store: ModelStore
    @Bindable var check: ModelCheck
    @State private var selected: String?
    @State private var importing = false
    @State private var copied = false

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
                    ForEach(store.items) { item in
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
                } header: {
                    Text("Models")
                } footer: {
                    Text("Each download is about 3 GB. Use Wi-Fi and keep Lite open until it finishes.")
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
                    NavigationLink("Talk with it") { ChatView(check: check) }
                        .disabled(!check.isLoaded)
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
                    Text("Paste them into the chat with Claude.")
                }
            }
            .navigationTitle("Model check")
            .fileImporter(isPresented: $importing, allowedContentTypes: [.data]) { result in
                if case .success(let url) = result {
                    Task { await store.importFile(from: url) }
                }
            }
            .task {
                while !Task.isCancelled {
                    check.refreshMemory()
                    try? await Task.sleep(for: .seconds(1))
                }
            }
        }
    }

    /// The chosen model, or the first one that is ready.
    private var currentSelection: String? {
        let ready = store.items.filter { $0.state == .ready }.map(\.fileName)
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
