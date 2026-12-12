import Darwin
import Dispatch

/// Часы диктовки из TelegramMessenger/Dictator (MIT) — для свежести DictationMeter.
enum DictationClock {
    static let millisecond: UInt64 = 1_000_000
    static let second: UInt64 = 1_000_000_000

    static func now() -> UInt64 {
        clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
    }

    static func saturating(_ time: UInt64, since start: UInt64) -> UInt64 {
        time >= start ? time - start : 0
    }
}
