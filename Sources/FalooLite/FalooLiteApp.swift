import SwiftUI

@main
struct FalooLiteApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}

struct ContentView: View {
    @State private var recorder = Recorder()

    var body: some View {
        VStack(spacing: 24) {
            Text(status)
                .font(.headline)
                .multilineTextAlignment(.center)
            Button(recorder.phase == .recording ? "Stop" : "Record") {
                Task { await recorder.toggleRecording() }
            }
            .buttonStyle(.borderedProminent)
            .disabled(recorder.phase == .playing)
            Button("Play") { recorder.play() }
                .disabled(!recorder.hasTake || recorder.phase != .idle)
        }
        .padding()
    }

    private var status: String {
        switch recorder.phase {
        case .denied: return "Microphone access is off. You can turn it on in Settings."
        case .recording: return "Recording…"
        case .playing: return "Playing"
        case .idle: return recorder.hasTake ? String(format: "Recorded %.1f s", recorder.seconds) : "Ready"
        }
    }
}
