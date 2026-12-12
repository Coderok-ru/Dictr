import Foundation

/// Общий контракт ASR-движков Dictr.
protocol SpeechRecognizing: AnyObject {
    var onUpdate: (@Sendable (TranscriptUpdate) -> Void)? { get set }
    func append(_ samples: [Float])
    func cancel() async
}

extension SpeechEngine: SpeechRecognizing {}
extension ParakeetEngine: SpeechRecognizing {}
extension TinyAsrEngine: SpeechRecognizing {}

enum FinishTimeout {
    static let seconds: TimeInterval = 4

    static func run<T: Sendable>(_ operation: @Sendable @escaping () async throws -> T) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await operation() }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                throw SpeechEngineError.failed("Распознавание заняло слишком много времени")
            }
            let value = try await group.next()!
            group.cancelAll()
            return value
        }
    }
}
