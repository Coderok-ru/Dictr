@preconcurrency import AVFoundation
import FluidAudio
import Foundation

/// Локальный движок распознавания речи на моделях NVIDIA Parakeet TDT (CoreML / Neural Engine)
/// через пакет FluidAudio (Apache 2.0). Работает без Whisper и без облачных API.
final class ParakeetEngine: @unchecked Sendable {
    var onUpdate: (@Sendable (TranscriptUpdate) -> Void)?
    var onDownloadProgress: (@Sendable (Double) -> Void)?

    private let lock = NSLock()
    private var cachedModels: AsrModels?
    private var cachedVersion: AsrModelVersion?
    private var manager: SlidingWindowAsrManager?
    private var updatesTask: Task<Void, Never>?
    private var chunkContinuation: AsyncStream<AVAudioPCMBuffer>.Continuation?

    private var version: AsrModelVersion

    init(version: AsrModelVersion = .v3) {
        self.version = version
    }

    func setVersion(_ version: AsrModelVersion) {
        lock.withLock {
            self.version = version
            if cachedVersion != version {
                cachedModels = nil
            }
        }
    }

    /// Модель уже лежит в кэше FluidAudio — можно сразу выбрать без кнопки «Скачать».
    static func isCached(_ version: AsrModelVersion) -> Bool {
        AsrModels.modelsExist(
            at: AsrModels.defaultCacheDirectory(for: version),
            version: version
        )
    }

    func ensureModel() async throws {
        let (existing, targetVersion) = lock.withLock { (cachedModels, version) }
        if existing != nil, cachedVersion == targetVersion { return }
        let loaded = try await AsrModels.downloadAndLoad(
            version: targetVersion,
            progressHandler: { [weak self] progress in
                self?.onDownloadProgress?(progress.fractionCompleted)
            }
        )
        lock.withLock {
            cachedModels = loaded
            cachedVersion = targetVersion
        }
    }

    func prepare() async {
        try? await ensureModel()
    }

    func start() async throws {
        try await ensureModel()
        let (models, _) = lock.withLock { (cachedModels, version) }
        guard let models else { throw SpeechEngineError.modelUnavailable }

        let manager = SlidingWindowAsrManager(config: .default)
        try await manager.loadModels(models)
        try await manager.startStreaming(source: .microphone)

        let (buffers, continuation) = AsyncStream<AVAudioPCMBuffer>.makeStream()
        chunkContinuation = continuation

        // Пересылаем буферы в менеджер последовательно.
        let forwardTask = Task {
            for await buffer in buffers {
                await manager.streamAudio(buffer)
            }
        }

        let onUpdate = onUpdate
        updatesTask = Task {
            for await update in await manager.transcriptionUpdates {
                onUpdate?(TranscriptUpdate(
                    committed: update.confirmedTranscript,
                    volatile: update.volatileTranscript
                ))
            }
            _ = forwardTask
        }

        lock.withLock {
            self.manager = manager
        }
    }

    func append(_ samples: [Float]) {
        guard let buffer = Self.makeBuffer(samples) else { return }
        chunkContinuation?.yield(buffer)
    }

    func finish() async throws -> String {
        chunkContinuation?.finish()
        chunkContinuation = nil
        guard let manager = lock.withLock({ self.manager }) else {
            throw SpeechEngineError.noSpeech
        }
        do {
            let text = try await manager.finish()
            updatesTask?.cancel()
            updatesTask = nil
            lock.withLock { self.manager = nil }
            let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if cleaned.isEmpty { throw SpeechEngineError.noSpeech }
            return cleaned
        } catch {
            updatesTask?.cancel()
            updatesTask = nil
            lock.withLock { self.manager = nil }
            if let engineError = error as? SpeechEngineError { throw engineError }
            throw SpeechEngineError.failed(error.localizedDescription)
        }
    }

    func cancel() async {
        chunkContinuation?.finish()
        chunkContinuation = nil
        let manager = lock.withLock { () -> SlidingWindowAsrManager? in
            let current = self.manager
            self.manager = nil
            return current
        }
        if let manager {
            _ = try? await manager.finish()
        }
        updatesTask?.cancel()
        updatesTask = nil
    }

    private static func makeBuffer(_ samples: [Float]) -> AVAudioPCMBuffer? {
        guard !samples.isEmpty,
              let buffer = AVAudioPCMBuffer(
                pcmFormat: AudioCapture.canonicalFormat,
                frameCapacity: AVAudioFrameCount(samples.count)
              ),
              let channel = buffer.floatChannelData?[0] else { return nil }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { channel.update(from: $0.baseAddress!, count: samples.count) }
        return buffer
    }
}
