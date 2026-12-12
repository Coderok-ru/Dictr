import AVFoundation
import Foundation

/// Короткие мягкие сигналы начала, завершения и отмены диктовки.
/// Генерируются на лету — никаких внешних аудиофайлов.
final class SoundPlayer: @unchecked Sendable {
    static let shared = SoundPlayer()

    private let queue = DispatchQueue(label: "app.dictr.sounds", qos: .userInitiated)
    private let engine = AVAudioEngine()
    private let playerNode = AVAudioPlayerNode()
    private var format: AVAudioFormat?
    private var buffers: [String: AVAudioPCMBuffer] = [:]

    private init() {}

    func prepare() {
        queue.async { [self] in
            guard format == nil else { return }
            let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
            self.format = format
            buffers["start"] = makeTone(notes: [(880, 0.06), (1320, 0.09)], format: format)
            buffers["stop"] = makeTone(notes: [(1320, 0.05), (880, 0.08)], format: format)
            buffers["cancel"] = makeTone(notes: [(520, 0.1)], format: format)
            engine.attach(playerNode)
            engine.connect(playerNode, to: engine.mainMixerNode, format: format)
            engine.mainMixerNode.outputVolume = Float(max(0, min(1, SettingsStoreSnapshot.soundVolume)))
            try? engine.start()
        }
    }

    func play(_ name: String) {
        queue.async { [self] in
            guard SettingsStoreSnapshot.soundsEnabled, let buffer = buffers[name] else { return }
            engine.mainMixerNode.outputVolume = Float(max(0, min(1, SettingsStoreSnapshot.soundVolume)))
            if !engine.isRunning { try? engine.start() }
            playerNode.scheduleBuffer(buffer, at: nil, options: .interrupts)
            playerNode.play()
        }
    }

    private func makeTone(notes: [(Double, Double)], format: AVAudioFormat) -> AVAudioPCMBuffer? {
        let sampleRate = format.sampleRate
        let total = notes.reduce(0.0) { $0 + $1.1 }
        let frames = AVAudioFrameCount(total * sampleRate)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames),
              let channel = buffer.floatChannelData?[0] else { return nil }
        buffer.frameLength = frames
        var offset = 0
        for (frequency, duration) in notes {
            let count = Int(duration * sampleRate)
            for i in 0..<count {
                let t = Double(i) / sampleRate
                let envelope = exp(-t * 28) * min(1.0, t * 400)
                channel[offset + i] = Float(sin(2 * .pi * frequency * t) * envelope * 0.5)
            }
            offset += count
        }
        return buffer
    }
}

/// Потокобезопасное чтение флага звука без обращения к MainActor из аудиопотока.
enum SettingsStoreSnapshot {
    nonisolated(unsafe) static var soundsEnabled = true
    nonisolated(unsafe) static var soundVolume: Double = 0.45
}
