import AVFoundation
import Observation

/// Records one take as 16 kHz mono 16-bit PCM (the input format of the speech recogniser) and plays it back.
@MainActor
@Observable
final class Recorder {
    enum Phase { case idle, recording, playing, denied }

    private(set) var phase: Phase = .idle
    private(set) var seconds: Double = 0
    private(set) var hasTake = false

    private var recorder: AVAudioRecorder?
    private var player: AVAudioPlayer?
    private let url = FileManager.default.temporaryDirectory.appendingPathComponent("take.wav")

    func toggleRecording() async {
        if phase == .recording {
            stopRecording()
            return
        }
        guard await AVAudioApplication.requestRecordPermission() else {
            phase = .denied
            return
        }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker])
            try session.setActive(true)
            let settings: [String: Any] = [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: 16_000,
                AVNumberOfChannelsKey: 1,
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false,
            ]
            let take = try AVAudioRecorder(url: url, settings: settings)
            guard take.record() else { return }
            recorder = take
            phase = .recording
        } catch {
            phase = .idle
        }
    }

    private func stopRecording() {
        seconds = recorder?.currentTime ?? 0
        recorder?.stop()
        recorder = nil
        hasTake = seconds > 0
        phase = .idle
    }

    func play() {
        guard hasTake, let take = try? AVAudioPlayer(contentsOf: url) else { return }
        player = take
        take.play()
        phase = .playing
        let length = take.duration
        Task {
            try? await Task.sleep(for: .seconds(length + 0.1))
            if phase == .playing { phase = .idle }
        }
    }
}
