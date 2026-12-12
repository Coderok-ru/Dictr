@preconcurrency import AVFoundation
import Foundation
import Speech

struct TranscriptUpdate: Sendable {
    var committed: String
    var volatile: String

    var fullText: String {
        guard !committed.isEmpty else { return volatile }
        guard !volatile.isEmpty else { return committed }
        if volatile.first?.isPunctuation == true || committed.last?.isWhitespace == true || volatile.first?.isWhitespace == true {
            return committed + volatile
        }
        return committed + " " + volatile
    }
}

enum SpeechEngineError: LocalizedError {
    case modelUnavailable
    case permissionDenied
    case noSpeech
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .modelUnavailable: return "Модель распознавания ещё загружается или недоступна для этого языка"
        case .permissionDenied: return "Нет разрешения на распознавание речи"
        case .noSpeech: return "Речь не распознана"
        case .failed(let message): return message
        }
    }
}

/// Потоковое распознавание речи через Apple SpeechAnalyzer (macOS 26+)
/// с запасным вариантом SFSpeechRecognizer для macOS 14–15.
/// Архитектура повторяет AppleAnalyzerRecognizer из TelegramMessenger/Dictator (MIT).
final class SpeechEngine: @unchecked Sendable {
    var onUpdate: (@Sendable (TranscriptUpdate) -> Void)?

    private struct Segment: Sendable {
        var start: Double
        var end: Double
        var text: String
        var isFinal: Bool
    }

    private final class Accumulator: @unchecked Sendable {
        private let lock = NSLock()
        private var segments: [Segment] = []

        func add(_ segment: Segment) -> TranscriptUpdate {
            lock.withLock {
                if segment.isFinal {
                    segments.removeAll { $0.start >= segment.start - 0.01 && !$0.isFinal }
                    segments.append(segment)
                } else if let index = segments.lastIndex(where: { !$0.isFinal && $0.start >= segment.start - 0.01 }) {
                    segments[index] = segment
                } else {
                    segments.append(segment)
                }
                return snapshot()
            }
        }

        func snapshot() -> TranscriptUpdate {
            let committed = segments.filter(\.isFinal).map(\.text).joined(separator: " ")
            let volatile = segments.filter { !$0.isFinal }.map(\.text).joined(separator: " ")
            return TranscriptUpdate(committed: committed, volatile: volatile)
        }

        func reset() {
            lock.withLock { segments.removeAll() }
        }
    }

    @available(macOS 26.0, *)
    private struct Prepared: @unchecked Sendable {
        let module: any SpeechModule
        let analyzer: SpeechAnalyzer
        let format: AVAudioFormat
    }

    @available(macOS 26.0, *)
    private final class AnalyzerState: @unchecked Sendable {
        var spare: Prepared?
        var current: Prepared?
        var continuation: AsyncStream<AnalyzerInput>.Continuation?
        var resultsTask: Task<String, Error>?
        var startedTask: Task<Void, Error>?
        var converter: AVAudioConverter?
    }

    private let lock = NSLock()
    private let accumulator = Accumulator()
    private var preparedLocale: Locale?
    private var analyzerState: AnyObject?
    private var pending: [Float] = []

    private static let feedSamples = 1920 // 120 мс при 16 кГц

    @available(macOS 26.0, *)
    private func state() -> AnalyzerState {
        if let existing = analyzerState as? AnalyzerState { return existing }
        let created = AnalyzerState()
        analyzerState = created
        return created
    }

    // MARK: - Подготовка модели и запасного анализатора

    func ensureModel(for locale: Locale) async throws {
        guard #available(macOS 26.0, *) else { return }
        guard SFSpeechRecognizer.authorizationStatus() == .authorized else {
            throw SpeechEngineError.permissionDenied
        }
        let target = try await resolveLocale(locale)
        let module = makeModule(for: target)
        let status = await AssetInventory.status(forModules: [module])
        if status == .installed { return }
        guard status == .supported || status == .downloading else {
            throw SpeechEngineError.modelUnavailable
        }
        _ = try? await AssetInventory.reserve(locale: target)
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [module]) {
            try await request.downloadAndInstall()
        }
    }

    func prepare(locale: Locale) async {
        guard #available(macOS 26.0, *) else { return }
        guard let target = try? await resolveLocale(locale) else { return }
        preparedLocale = target
        do {
            try await ensureModel(for: target)
            let prepared = try await makePrepared(locale: target)
            lock.withLock {
                let state = state()
                if state.spare == nil { state.spare = prepared }
            }
        } catch {
            NSLog("Dictr: prepare speech failed: \(error.localizedDescription)")
        }
    }

    private func resolveLocale(_ locale: Locale) async throws -> Locale {
        if #available(macOS 26.0, *) {
            let supported = await DictationTranscriber.supportedLocales
            if let match = supported.first(where: { $0.identifier(.bcp47) == locale.identifier(.bcp47) }) {
                return match
            }
            if let equivalent = await DictationTranscriber.supportedLocale(equivalentTo: locale) {
                return equivalent
            }
            if let base = supported.first(where: { $0.language.languageCode == locale.language.languageCode }) {
                return base
            }
        }
        return locale
    }

    @available(macOS 26.0, *)
    private func makeModule(for locale: Locale) -> any SpeechModule {
        DictationTranscriber(
            locale: locale,
            contentHints: [],
            transcriptionOptions: [.punctuation],
            reportingOptions: [.volatileResults],
            attributeOptions: [.transcriptionConfidence]
        )
    }

    @available(macOS 26.0, *)
    private func makePrepared(locale: Locale) async throws -> Prepared {
        let module = makeModule(for: locale)
        let format = await SpeechAnalyzer.bestAvailableAudioFormat(
            compatibleWith: [module],
            considering: AudioCapture.canonicalFormat
        ) ?? AudioCapture.canonicalFormat
        let analyzer = SpeechAnalyzer(
            modules: [module],
            options: SpeechAnalyzer.Options(priority: .userInitiated, modelRetention: .lingering)
        )
        try await analyzer.prepareToAnalyze(in: format)
        return Prepared(module: module, analyzer: analyzer, format: format)
    }

    // MARK: - Сессия распознавания

    func start(locale: Locale) async throws {
        accumulator.reset()
        lock.withLock {
            pending = []
        }
        if #available(macOS 26.0, *) {
            try await startAnalyzer(locale: locale)
        } else {
            throw SpeechEngineError.failed("Для macOS 14–15 требуется системный режим диктовки")
        }
    }

    @available(macOS 26.0, *)
    private func startAnalyzer(locale: Locale) async throws {
        let target = preparedLocale ?? locale
        let cached: Prepared? = lock.withLock {
            let state = state()
            if let spare = state.spare, preparedLocale == locale {
                state.spare = nil
                return spare
            }
            return nil
        }
        let ready: Prepared
        if let cached {
            ready = cached
        } else {
            try await ensureModel(for: target)
            ready = try await makePrepared(locale: target)
        }
        try startWithPrepared(ready, locale: target)
    }

    @available(macOS 26.0, *)
    private func startWithPrepared(_ ready: Prepared, locale: Locale) throws {
        let (inputs, continuation) = AsyncStream<AnalyzerInput>.makeStream()
        let accumulator = accumulator
        let module = ready.module
        let onUpdate = onUpdate

        let results = Task<String, Error> {
            var transcript = ""
            if let transcriber = module as? DictationTranscriber {
                for try await result in transcriber.results {
                    let text = String(result.text.characters)
                    let update = accumulator.add(Segment(
                        start: result.range.start.seconds,
                        end: CMTimeRangeGetEnd(result.range).seconds,
                        text: text,
                        isFinal: result.isFinal
                    ))
                    onUpdate?(update)
                    if result.isFinal {
                        if !transcript.isEmpty && !text.hasPrefix(" ") && !text.isEmpty { transcript += " " }
                        transcript += text
                    }
                }
            }
            return transcript
        }
        let analyzer = ready.analyzer
        let started = Task { try await analyzer.start(inputSequence: inputs) }
        let converter = ready.format == AudioCapture.canonicalFormat
            ? nil
            : AVAudioConverter(from: AudioCapture.canonicalFormat, to: ready.format)

        lock.withLock {
            let state = state()
            state.current = ready
            state.continuation = continuation
            state.resultsTask = results
            state.startedTask = started
            state.converter = converter
        }
    }

    func append(_ samples: [Float]) {
        let chunk: [Float]? = lock.withLock {
            pending += samples
            guard pending.count >= Self.feedSamples else { return nil }
            let chunk = pending
            pending = []
            return chunk
        }
        if let chunk, #available(macOS 26.0, *) {
            feed(chunk)
        }
    }

    @available(macOS 26.0, *)
    private func feed(_ samples: [Float]) {
        let (continuation, converter, format) = lock.withLock {
            let state = state()
            return (state.continuation, state.converter, state.current?.format)
        }
        guard let continuation, let format,
              let buffer = Self.makeBuffer(samples, format: AudioCapture.canonicalFormat) else { return }

        guard let converter else {
            continuation.yield(AnalyzerInput(buffer: buffer))
            return
        }
        let ratio = format.sampleRate / AudioCapture.sampleRate
        guard let output = AVAudioPCMBuffer(
            pcmFormat: format,
            frameCapacity: AVAudioFrameCount(Double(samples.count) * ratio) + 64
        ) else { return }
        var supplied = false
        var error: NSError?
        converter.convert(to: output, error: &error) { _, status in
            if supplied {
                status.pointee = .noDataNow
                return nil
            }
            supplied = true
            status.pointee = .haveData
            return buffer
        }
        if error == nil, output.frameLength > 0 {
            continuation.yield(AnalyzerInput(buffer: output))
        }
    }

    func finish() async throws -> String {
        guard #available(macOS 26.0, *) else { throw SpeechEngineError.noSpeech }
        let rest = lock.withLock { () -> [Float] in
            let rest = pending
            pending = []
            return rest
        }
        feed(rest)

        let (prepared, continuation, results, started) = lock.withLock {
            let state = state()
            return (state.current, state.continuation, state.resultsTask, state.startedTask)
        }
        guard let prepared, let continuation, let results else {
            throw SpeechEngineError.noSpeech
        }
        continuation.finish()
        do {
            try await started?.value
            try await prepared.analyzer.finalizeAndFinishThroughEndOfInput()
            let text = try await results.value
            resetSession()
            prepareSpare()
            let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if cleaned.isEmpty { throw SpeechEngineError.noSpeech }
            return cleaned
        } catch {
            resetSession()
            prepareSpare()
            if let engineError = error as? SpeechEngineError { throw engineError }
            throw SpeechEngineError.failed(error.localizedDescription)
        }
    }

    func cancel() async {
        guard #available(macOS 26.0, *) else { return }
        let (prepared, continuation, results) = lock.withLock {
            let state = state()
            return (state.current, state.continuation, state.resultsTask)
        }
        continuation?.finish()
        if let prepared {
            await prepared.analyzer.cancelAndFinishNow()
        }
        results?.cancel()
        resetSession()
        prepareSpare()
    }

    private func resetSession() {
        lock.withLock {
            if #available(macOS 26.0, *) {
                let state = state()
                state.current = nil
                state.continuation = nil
                state.resultsTask = nil
                state.startedTask = nil
                state.converter = nil
            }
            pending = []
        }
        accumulator.reset()
    }

    private func prepareSpare() {
        let locale = preparedLocale
        guard let locale else { return }
        Task.detached(priority: .utility) { [weak self] in
            guard let self, #available(macOS 26.0, *) else { return }
            guard let prepared = try? await self.makePrepared(locale: locale) else { return }
            self.lock.withLock {
                let state = self.state()
                if state.spare == nil { state.spare = prepared }
            }
        }
    }

    private static func makeBuffer(_ samples: [Float], format: AVAudioFormat) -> AVAudioPCMBuffer? {
        guard !samples.isEmpty,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
              let channel = buffer.floatChannelData?[0] else { return nil }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { channel.update(from: $0.baseAddress!, count: samples.count) }
        return buffer
    }
}
