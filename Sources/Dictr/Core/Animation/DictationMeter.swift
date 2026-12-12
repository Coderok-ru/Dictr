import Foundation
import os

/// Уровни громкости из Dictator `DictationAudio` (MIT) — только meter-часть.
enum DictationLevels {
    static let blockSamples = 160

    static func dbfs(_ value: Float) -> Float {
        20 * log10(max(value, 1e-6))
    }

    static func level(of block: ArraySlice<Float>) -> (rms: Float, peak: Float) {
        var squares: Float = 0
        var peak: Float = 0
        for sample in block {
            squares += sample * sample
            peak = max(peak, abs(sample))
        }
        return ((squares / Float(block.count)).squareRoot(), peak)
    }
}

struct DictationMeterReading: Equatable, Sendable {
    var rms: Float
    var peak: Float
    var at: UInt64

    var rmsDBFS: Float { DictationLevels.dbfs(rms) }
}

/// Скользящий уровень микрофона для волны DotScope и intensity перелёта.
final class DictationMeter: @unchecked Sendable {
    static let freshness = 250 * DictationClock.millisecond
    private let lock = OSAllocatedUnfairLock<DictationMeterReading?>(initialState: nil)

    func publish(_ reading: DictationMeterReading) {
        lock.withLock { $0 = reading }
    }

    func reading(now: UInt64) -> DictationMeterReading? {
        lock.withLock { reading in
            guard let reading, DictationClock.saturating(now, since: reading.at) <= Self.freshness else {
                return nil
            }
            return reading
        }
    }

    func ingest(_ samples: [Float], endingAt end: UInt64) {
        guard !samples.isEmpty else { return }
        let size = DictationLevels.blockSamples
        let start = (samples.count - 1) / size * size
        let last = DictationLevels.level(of: samples[start...])
        publish(DictationMeterReading(rms: last.rms, peak: last.peak, at: end))
    }
}
