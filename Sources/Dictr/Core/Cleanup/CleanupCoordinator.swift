import AppKit
import Foundation
import DictrCore
import os

private let cleanupLog = Logger(subsystem: "app.dictr", category: "cleanup")

enum CleanupStatus: Equatable, Sendable {
    case idle
    case running
    case unchanged(seconds: Double)
    case revised(seconds: Double)
    case skipped(String)
    case failed(String)
}

/// insert → revise (по умолчанию) или clean → paste.
final class CleanupCoordinator: @unchecked Sendable {
    static let shared = CleanupCoordinator()

    private let lock = NSLock()
    private var task: Task<Void, Never>?
    private var session: UInt64?
    private var pausedUntil = Date.distantPast
    private var statusValue: CleanupStatus = .idle

    var status: CleanupStatus {
        lock.withLock { statusValue }
    }

    private init() {}

    func cancel() {
        lock.withLock {
            task?.cancel()
            task = nil
            session = nil
            statusValue = .idle
        }
    }

    func handle(
        session: UInt64,
        raw: String,
        settings: CleanupSettingsSnapshot,
        mode: CleanupMode,
        paste: @escaping @Sendable (String, CleanupAnchor?) -> Void,
        onStatus: (@Sendable (CleanupStatus) -> Void)? = nil
    ) {
        cancel()
        guard settings.enabled else {
            paste(raw, nil)
            publish(.idle, onStatus)
            return
        }
        if CleanupReplacer.focusedIsSecure() {
            paste(raw, nil)
            publish(.skipped("поле пароля"), onStatus)
            return
        }
        guard DictationCleanup.worthCleaning(raw) else {
            paste(raw, nil)
            publish(.skipped("слишком коротко"), onStatus)
            return
        }
        if Date() < lock.withLock({ pausedUntil }) {
            paste(raw, nil)
            publish(.skipped("пауза после медленного ответа"), onStatus)
            return
        }
        if settings.apiKey.isEmpty, !settings.allowsEmptyKey {
            paste(raw, nil)
            publish(.skipped("нет API-ключа"), onStatus)
            return
        }

        switch mode {
        case .cleanThenPaste:
            runCleanThenPaste(session: session, raw: raw, settings: settings, paste: paste, onStatus: onStatus)
        case .insertThenRevise:
            runInsertThenRevise(session: session, raw: raw, settings: settings, paste: paste, onStatus: onStatus)
        }
    }

    private func runCleanThenPaste(
        session: UInt64,
        raw: String,
        settings: CleanupSettingsSnapshot,
        paste: @escaping @Sendable (String, CleanupAnchor?) -> Void,
        onStatus: (@Sendable (CleanupStatus) -> Void)?
    ) {
        publish(.running, onStatus)
        let work = Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            let started = Date()
            do {
                let cleaned = try await self.clean(raw, settings: settings)
                let elapsed = Date().timeIntervalSince(started)
                if Task.isCancelled || !self.isCurrent(session) { return }
                if cleaned == raw {
                    paste(raw, nil)
                    self.publish(.unchanged(seconds: elapsed), onStatus)
                } else {
                    paste(cleaned, nil)
                    self.publish(.revised(seconds: elapsed), onStatus)
                }
            } catch {
                if Task.isCancelled || !self.isCurrent(session) { return }
                let elapsed = Date().timeIntervalSince(started)
                self.noteFailure(elapsed: elapsed)
                paste(raw, nil)
                self.publish(.failed(error.localizedDescription), onStatus)
            }
        }
        lock.withLock {
            self.session = session
            self.task = work
        }
    }

    private func runInsertThenRevise(
        session: UInt64,
        raw: String,
        settings: CleanupSettingsSnapshot,
        paste: @escaping @Sendable (String, CleanupAnchor?) -> Void,
        onStatus: (@Sendable (CleanupStatus) -> Void)?
    ) {
        let pre = CleanupReplacer.capturePreInsert()
        paste(raw, pre)
        publish(.running, onStatus)
        let work = Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            let started = Date()
            do {
                let cleaned = try await self.clean(raw, settings: settings)
                let elapsed = Date().timeIntervalSince(started)
                if Task.isCancelled || !self.isCurrent(session) { return }
                guard let accepted = DictationCleanup.accept(original: raw, answer: cleaned) else {
                    cleanupLog.notice("cleanup: model answer rejected by validator")
                    self.publish(.skipped("модель ответила странно — оставил как есть"), onStatus)
                    return
                }
                if accepted == raw {
                    self.publish(.unchanged(seconds: elapsed), onStatus)
                    return
                }
                let anchor = CleanupReplacer.finalize(pre, inserted: raw)
                let replaced: Bool
                if let anchor {
                    replaced = CleanupReplacer.replace(anchor, with: accepted)
                } else {
                    replaced = false
                    cleanupLog.notice("cleanup: no AX anchor, left raw text")
                }
                if replaced {
                    self.publish(.revised(seconds: elapsed), onStatus)
                } else {
                    // Поле не дало заменить — хотя бы кладём правку в буфер, чтобы было видно результат.
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(accepted, forType: .string)
                    cleanupLog.notice("cleanup: replace failed, correction copied to pasteboard")
                    self.publish(.skipped("правка в буфере ⌘V"), onStatus)
                }
            } catch {
                if Task.isCancelled || !self.isCurrent(session) { return }
                let elapsed = Date().timeIntervalSince(started)
                self.noteFailure(elapsed: elapsed)
                self.publish(.failed(error.localizedDescription), onStatus)
            }
        }
        lock.withLock {
            self.session = session
            self.task = work
        }
    }

    private func clean(_ raw: String, settings: CleanupSettingsSnapshot) async throws -> String {
        let client = CleanupClient(
            baseURL: settings.baseURL,
            apiKey: settings.apiKey.isEmpty ? "ollama" : settings.apiKey,
            model: settings.model,
            timeout: settings.timeout,
            usePrediction: settings.usePrediction
        )
        let answer = try await client.complete(
            system: DictationCleanup.system,
            user: DictationCleanup.prompt(raw),
            prediction: raw
        )
        return DictationCleanup.accept(original: raw, answer: answer) ?? raw
    }

    private func isCurrent(_ session: UInt64) -> Bool {
        lock.withLock { self.session == session }
    }

    private func noteFailure(elapsed: TimeInterval) {
        guard elapsed >= DictationCleanup.slowFailure else { return }
        lock.withLock {
            pausedUntil = Date().addingTimeInterval(DictationCleanup.pauseAfterSlowFailure)
        }
        cleanupLog.notice("cleanup paused for \(DictationCleanup.pauseAfterSlowFailure, format: .fixed(precision: 0))s after slow failure")
    }

    private func publish(_ status: CleanupStatus, _ onStatus: (@Sendable (CleanupStatus) -> Void)?) {
        lock.withLock { statusValue = status }
        onStatus?(status)
        cleanupLog.notice("cleanup status: \(String(describing: status), privacy: .public)")
    }
}

enum CleanupMode: String, CaseIterable, Identifiable, Sendable {
    case insertThenRevise
    case cleanThenPaste

    var id: String { rawValue }

    var title: String {
        switch self {
        case .insertThenRevise: return "Сначала вставить"
        case .cleanThenPaste: return "Сначала поправить"
        }
    }

    var subtitle: String {
        switch self {
        case .insertThenRevise: return "Текст сразу в поле, правка подменяет его в фоне"
        case .cleanThenPaste: return "Как в Dictator: сначала модель, потом вставка"
        }
    }
}

struct CleanupSettingsSnapshot: Sendable {
    var enabled: Bool
    var baseURL: String
    var apiKey: String
    var model: String
    var timeout: TimeInterval
    var usePrediction: Bool
    var allowsEmptyKey: Bool
}

enum CleanupProviderPreset: String, CaseIterable, Identifiable {
    case openrouter
    case openai
    case groq
    case ollama
    case custom

    var id: String { rawValue }

    var title: String {
        switch self {
        case .openrouter: return "OpenRouter"
        case .openai: return "OpenAI"
        case .groq: return "Groq"
        case .ollama: return "Ollama"
        case .custom: return "Свой"
        }
    }

    var baseURL: String {
        switch self {
        case .openrouter: return "https://openrouter.ai/api/v1"
        case .openai: return "https://api.openai.com/v1"
        case .groq: return "https://api.groq.com/openai/v1"
        case .ollama: return "http://127.0.0.1:11434/v1"
        case .custom: return ""
        }
    }

    var defaultModel: String {
        switch self {
        case .openrouter: return "google/gemini-2.5-flash-lite"
        case .openai: return "gpt-4o-mini"
        case .groq: return "llama-3.1-8b-instant"
        case .ollama: return "llama3.2"
        case .custom: return "google/gemini-2.5-flash-lite"
        }
    }

    var allowsEmptyKey: Bool { self == .ollama }

    static func matching(baseURL: String) -> CleanupProviderPreset {
        let normalized = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
        for preset in allCases where preset != .custom {
            if normalized == preset.baseURL.lowercased() { return preset }
        }
        return .custom
    }
}
