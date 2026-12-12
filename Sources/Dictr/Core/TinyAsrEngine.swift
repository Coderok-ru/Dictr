import Foundation
import os

/// Локальное распознавание речи моделью tinyasr (GPL-3.0) через отдельный процесс `tinyasr-helper`.
///
/// Хелпер живёт всё время работы Dictr: модели загружаются один раз, а каждая диктовка — это запрос
/// `transcribe <lang>`, поток float32-сэмплов и метка конца или отмены (протокол — в `Helpers/tinyasr-helper`).
final class TinyAsrEngine: @unchecked Sendable {
    /// Языки модели `en-ru-uk`.
    static let languages: Set<String> = ["en", "ru", "uk"]

    var onUpdate: (@Sendable (TranscriptUpdate) -> Void)?

    private static let endMark: UInt32 = 0x7FC0_DEAD
    private static let cancelMark: UInt32 = 0x7FC0_BEEF
    private static let startTimeout: TimeInterval = 20
    private static let finishTimeout: TimeInterval = 15

    private enum Phase {
        case idle
        /// Сессия открыта, ответы относятся к ней.
        case streaming
        /// Отправлена отмена: ответы пропускаются до `{"cancelled":true}`.
        case cancelling
    }

    private let logger = Logger(subsystem: "app.dictr", category: "tinyasr")
    private let writeQueue = DispatchQueue(label: "app.dictr.tinyasr.write", qos: .userInteractive)
    private let lock = NSLock()

    private var process: Process?
    private var input: FileHandle?
    private var carry = Data()
    private var ready: CheckedContinuation<Void, Error>?
    private var isReady = false
    private var phase = Phase.idle
    private var pendingCancels = 0
    private var finishing: CheckedContinuation<String, Error>?
    private var finishID = 0
    private var launchID = 0
    private var launching: Task<Void, Error>?
    private var earlySamples: [Float] = []
    private var accepting = false

    /// Код языка для tinyasr: `ru`, `en`, `uk` или `auto`; `nil` — язык моделью не поддерживается.
    static func languageCode(for locale: Locale, languageID: String) -> String? {
        if languageID == "auto" {
            let code = locale.language.languageCode?.identifier ?? ""
            return languages.contains(code) ? code : "auto"
        }
        let code = locale.language.languageCode?.identifier ?? ""
        return languages.contains(code) ? code : nil
    }

    func ensureRunning() async throws {
        let task: Task<Void, Error>? = lock.withLock {
            if isReady && process?.isRunning == true { return nil }
            if let launching { return launching }
            let task = Task { try await self.launch() }
            launching = task
            return task
        }
        guard let task else { return }
        defer { lock.withLock { if launching == task { launching = nil } } }
        try await task.value
    }

    /// Начинает приём звука до открытия сессии; вызывать синхронно перед запуском микрофона.
    func begin() {
        lock.withLock {
            accepting = true
            earlySamples.removeAll(keepingCapacity: true)
        }
    }

    /// Открывает сессию. Сэмплы, пришедшие после `begin`, уходят сразу после запроса.
    func start(language: String) async throws {
        try await ensureRunning()
        let buffered: [Float]? = lock.withLock {
            guard accepting else { return nil }
            phase = .streaming
            let samples = earlySamples
            earlySamples.removeAll()
            return samples
        }
        guard let buffered else { return }
        write(Data("transcribe \(language)\n".utf8))
        if !buffered.isEmpty {
            write(Self.encode(buffered))
        }
    }

    func append(_ samples: [Float]) {
        let streaming: Bool = lock.withLock {
            if phase == .streaming { return true }
            if accepting { earlySamples.append(contentsOf: samples) }
            return false
        }
        if streaming {
            write(Self.encode(samples))
        }
    }

    func finish() async throws -> String {
        let streaming = lock.withLock { () -> Bool in
            accepting = false
            return phase == .streaming
        }
        guard streaming else { throw SpeechEngineError.noSpeech }
        let text = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<String, Error>) in
            let id: Int = lock.withLock {
                finishing = continuation
                finishID += 1
                return finishID
            }
            write(Self.mark(Self.endMark))
            writeQueue.asyncAfter(deadline: .now() + Self.finishTimeout) { [weak self] in
                guard let self, self.lock.withLock({ self.finishID == id }) else { return }
                self.resolveFinish(.failure(SpeechEngineError.failed("tinyasr не ответил вовремя")))
            }
        }
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.isEmpty { throw SpeechEngineError.noSpeech }
        return cleaned
    }

    func cancel() async {
        let shouldSend: Bool = lock.withLock {
            accepting = false
            earlySamples.removeAll()
            guard phase == .streaming else { return false }
            phase = .cancelling
            pendingCancels += 1
            return true
        }
        if shouldSend {
            write(Self.mark(Self.cancelMark))
        }
    }

    // MARK: - Процесс

    private func launch() async throws {
        let contents = Bundle.main.bundleURL.appendingPathComponent("Contents")
        let executable = contents.appendingPathComponent("Helpers/tinyasr-helper")
        let models = contents.appendingPathComponent("Resources/tinyasr")
        guard FileManager.default.isExecutableFile(atPath: executable.path) else {
            throw SpeechEngineError.failed("tinyasr не найден в приложении — пересоберите Dictr")
        }

        stopProcess()
        let process = Process()
        process.executableURL = executable
        process.arguments = ["--models", models.path, "--threads", String(Self.performanceCores())]
        process.qualityOfService = .userInteractive
        let stdin = Pipe()
        let stdout = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice

        stdout.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard let self else { return }
            if data.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            self.receive(data)
        }
        process.terminationHandler = { [weak self] finished in
            self?.terminated(status: finished.terminationStatus, process: finished)
        }

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let id: Int = lock.withLock {
                self.process = process
                self.input = stdin.fileHandleForWriting
                self.carry = Data()
                self.isReady = false
                self.phase = .idle
                self.pendingCancels = 0
                self.ready = continuation
                self.launchID += 1
                return self.launchID
            }
            do {
                try process.run()
                logger.notice("tinyasr-helper started, pid \(process.processIdentifier)")
            } catch {
                resolveReady(.failure(SpeechEngineError.failed("Не удалось запустить tinyasr: \(error.localizedDescription)")))
                return
            }
            writeQueue.asyncAfter(deadline: .now() + Self.startTimeout) { [weak self] in
                guard let self, self.lock.withLock({ self.launchID == id }) else { return }
                self.resolveReady(.failure(SpeechEngineError.failed("tinyasr не загрузил модель вовремя")))
            }
        }
    }

    private func stopProcess() {
        let old: Process? = lock.withLock {
            let current = process
            process = nil
            input = nil
            isReady = false
            phase = .idle
            return current
        }
        if let old, old.isRunning {
            old.terminationHandler = nil
            old.terminate()
        }
    }

    private func terminated(status: Int32, process finished: Process) {
        let current = lock.withLock { () -> Bool in
            guard process === finished else { return false }
            process = nil
            input = nil
            isReady = false
            phase = .idle
            return true
        }
        guard current else { return }
        logger.error("tinyasr-helper exited with status \(status)")
        let failure = SpeechEngineError.failed("tinyasr неожиданно завершился")
        resolveReady(.failure(failure))
        resolveFinish(.failure(failure))
    }

    private func write(_ data: Data) {
        let handle = lock.withLock { input }
        guard let handle else { return }
        writeQueue.async { [weak self] in
            do {
                try handle.write(contentsOf: data)
            } catch {
                self?.logger.error("tinyasr write failed: \(error.localizedDescription)")
            }
        }
    }

    // MARK: - Ответы хелпера

    private func receive(_ data: Data) {
        let lines: [Data] = lock.withLock {
            carry.append(data)
            var lines: [Data] = []
            while let index = carry.firstIndex(of: 0x0A) {
                lines.append(carry[carry.startIndex ..< index])
                carry.removeSubrange(carry.startIndex ... index)
            }
            return lines
        }
        for line in lines {
            handle(line)
        }
    }

    private func handle(_ line: Data) {
        guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { return }

        if object["ok"] as? Bool == true {
            lock.withLock { isReady = true }
            resolveReady(.success(()))
            return
        }
        if let message = object["error"] as? String {
            logger.error("tinyasr error: \(message, privacy: .public)")
            resolveReady(.failure(SpeechEngineError.failed("tinyasr: \(message)")))
            return
        }
        if object["cancelled"] as? Bool == true {
            lock.withLock {
                pendingCancels = max(0, pendingCancels - 1)
                if pendingCancels == 0, phase == .cancelling { phase = .idle }
            }
            return
        }

        let inSession = lock.withLock { phase == .streaming && pendingCancels == 0 }
        guard inSession else { return }

        if let text = object["final"] as? String {
            lock.withLock { phase = .idle }
            resolveFinish(.success(text))
        } else if let committed = object["committed"] as? String {
            onUpdate?(TranscriptUpdate(committed: committed, volatile: object["volatile"] as? String ?? ""))
        }
    }

    private func resolveReady(_ result: Result<Void, Error>) {
        let continuation: CheckedContinuation<Void, Error>? = lock.withLock {
            let current = ready
            ready = nil
            return current
        }
        continuation?.resume(with: result)
    }

    private func resolveFinish(_ result: Result<String, Error>) {
        let continuation: CheckedContinuation<String, Error>? = lock.withLock {
            let current = finishing
            finishing = nil
            if current != nil, case .failure = result { phase = .idle }
            return current
        }
        continuation?.resume(with: result)
    }

    // MARK: - Кодирование

    private static func encode(_ samples: [Float]) -> Data {
        var data = Data(capacity: samples.count * 4)
        for sample in samples {
            let value: Float = sample.isFinite ? min(max(sample, -1), 1) : 0
            withUnsafeBytes(of: value.bitPattern.littleEndian) { data.append(contentsOf: $0) }
        }
        return data
    }

    private static func mark(_ value: UInt32) -> Data {
        withUnsafeBytes(of: value.littleEndian) { Data($0) }
    }

    private static func performanceCores() -> Int {
        var count: Int32 = 0
        var size = MemoryLayout<Int32>.size
        if sysctlbyname("hw.perflevel0.physicalcpu", &count, &size, nil, 0) == 0, count > 0 {
            return Int(count)
        }
        return max(1, ProcessInfo.processInfo.activeProcessorCount / 2)
    }
}
