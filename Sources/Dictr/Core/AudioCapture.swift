import AVFoundation
import CoreAudio
import Foundation

/// Захват звука с микрофона и приведение к моно Float32 16 кГц для SpeechAnalyzer.
final class AudioCapture: @unchecked Sendable {
    static let sampleRate: Double = 16_000
    static let canonicalFormat = AVAudioFormat(
        commonFormat: .pcmFormatFloat32,
        sampleRate: sampleRate,
        channels: 1,
        interleaved: false
    )!

    private let lock = NSLock()
    private var engine: AVAudioEngine?
    /// UID устройства; пусто = системный вход по умолчанию.
    var preferredDeviceID: String = ""

    var isRunning: Bool {
        lock.withLock { engine?.isRunning ?? false }
    }

    /// Запускает запись. Колбэк `onSamples` вызывается на аудиопотоке.
    func start(onSamples: @escaping @Sendable ([Float]) -> Void) throws {
        try lock.withLock {
            if let engine, engine.isRunning { return }
            let engine = AVAudioEngine()
            let input = engine.inputNode
            if !preferredDeviceID.isEmpty {
                Self.applyInputDevice(preferredDeviceID, to: input)
            }
            let inputFormat = input.outputFormat(forBus: 0)
            guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
                throw NSError(domain: "Dictr.Audio", code: 1, userInfo: [
                    NSLocalizedDescriptionKey: "Микрофон недоступен"
                ])
            }

            let monoFormat = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: inputFormat.sampleRate,
                channels: 1,
                interleaved: false
            )!
            let needsResample = inputFormat.sampleRate != Self.sampleRate
            let converter = needsResample ? AVAudioConverter(from: monoFormat, to: Self.canonicalFormat) : nil

            input.installTap(onBus: 0, bufferSize: 2048, format: inputFormat) { buffer, _ in
                guard let mono = Self.downmix(buffer, to: monoFormat) else { return }
                let samples: [Float]
                if let converter {
                    let ratio = Self.sampleRate / monoFormat.sampleRate
                    let capacity = AVAudioFrameCount(Double(mono.frameLength) * ratio) + 64
                    guard let output = AVAudioPCMBuffer(pcmFormat: Self.canonicalFormat, frameCapacity: capacity) else { return }
                    var supplied = false
                    var error: NSError?
                    converter.convert(to: output, error: &error) { _, status in
                        if supplied {
                            status.pointee = .noDataNow
                            return nil
                        }
                        supplied = true
                        status.pointee = .haveData
                        return mono
                    }
                    guard error == nil, output.frameLength > 0, let channel = output.floatChannelData?[0] else { return }
                    samples = Array(UnsafeBufferPointer(start: channel, count: Int(output.frameLength)))
                } else {
                    guard let channel = mono.floatChannelData?[0] else { return }
                    samples = Array(UnsafeBufferPointer(start: channel, count: Int(mono.frameLength)))
                }
                onSamples(samples)
            }

            engine.prepare()
            try engine.start()
            self.engine = engine
        }
    }

    func stop() {
        lock.withLock {
            guard let engine else { return }
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            self.engine = nil
        }
    }

    private static func applyInputDevice(_ uid: String, to input: AVAudioInputNode) {
        guard let deviceID = audioDeviceID(forUID: uid),
              let audioUnit = input.audioUnit
        else { return }
        var id = deviceID
        let size = UInt32(MemoryLayout<AudioDeviceID>.size)
        AudioUnitSetProperty(
            audioUnit,
            kAudioOutputUnitProperty_CurrentDevice,
            kAudioUnitScope_Global,
            0,
            &id,
            size
        )
    }

    private static func audioDeviceID(forUID uid: String) -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &dataSize) == noErr else {
            return nil
        }
        let count = Int(dataSize) / MemoryLayout<AudioDeviceID>.size
        var devices = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &dataSize, &devices) == noErr else {
            return nil
        }
        for device in devices {
            var uidAddress = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyDeviceUID,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var cfUID: Unmanaged<CFString>?
            var uidSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
            guard AudioObjectGetPropertyData(device, &uidAddress, 0, nil, &uidSize, &cfUID) == noErr,
                  let value = cfUID?.takeUnretainedValue() as String?,
                  value == uid
            else { continue }
            return device
        }
        return nil
    }

    private static func downmix(_ buffer: AVAudioPCMBuffer, to format: AVAudioFormat) -> AVAudioPCMBuffer? {
        let frames = Int(buffer.frameLength)
        let channels = Int(buffer.format.channelCount)
        guard frames > 0, channels > 0,
              let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)),
              let destination = output.floatChannelData?[0] else { return nil }
        output.frameLength = AVAudioFrameCount(frames)
        for frame in 0..<frames {
            destination[frame] = 0
        }
        if let data = buffer.floatChannelData {
            let interleaved = buffer.format.isInterleaved
            for channel in 0..<channels {
                for frame in 0..<frames {
                    destination[frame] += interleaved ? data[0][frame * channels + channel] : data[channel][frame]
                }
            }
        } else if let int16 = buffer.int16ChannelData {
            let interleaved = buffer.format.isInterleaved
            let scale = 1.0 / Float(Int16.max)
            for channel in 0..<channels {
                for frame in 0..<frames {
                    let value = interleaved ? int16[0][frame * channels + channel] : int16[channel][frame]
                    destination[frame] += Float(value) * scale
                }
            }
        }
        for frame in 0..<frames {
            destination[frame] /= Float(channels)
        }
        return output
    }
}
