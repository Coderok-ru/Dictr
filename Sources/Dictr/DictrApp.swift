import AppKit
import Combine
import DictrCore
import os
import SwiftUI

private let appLogger = Logger(subsystem: "app.dictr", category: "session")

@main
@MainActor
enum DictrMain {
    static func main() {
        let app = NSApplication.shared
        let delegate = DictrAppDelegate()
        app.delegate = delegate
        app.run()
    }
}

@MainActor
final class DictrAppDelegate: NSObject, NSApplicationDelegate {
    private var subscriptions: Set<AnyCancellable> = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        NSApp.mainMenu = Self.makeMainMenu()
        AppModel.shared.start()
        StatusBarController.shared.install()

        Publishers.Merge3(
            AppModel.shared.objectWillChange,
            Permissions.shared.objectWillChange,
            SettingsStore.shared.objectWillChange
        )
        .receive(on: RunLoop.main)
        .sink { StatusBarController.shared.refresh() }
        .store(in: &subscriptions)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        SettingsWindowController.shared.show()
        return false
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false // Dictr всегда остаётся работать в фоне
    }

    @objc func showAbout(_ sender: Any?) {
        SettingsWindowController.shared.show(.about)
    }

    /// Строка меню не видна (accessory-приложение), но её сочетания работают в окне Dictr.
    private static func makeMainMenu() -> NSMenu {
        let main = NSMenu()

        let appMenu = NSMenu()
        let about = appMenu.addItem(
            withTitle: "О программе",
            action: #selector(DictrAppDelegate.showAbout(_:)),
            keyEquivalent: ""
        )
        about.target = NSApp.delegate
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Закрыть окно", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        appMenu.addItem(withTitle: "Выйти из Dictr", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let appItem = NSMenuItem()
        appItem.submenu = appMenu
        main.addItem(appItem)

        let edit = NSMenu(title: "Правка")
        edit.addItem(withTitle: "Отменить", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = edit.addItem(withTitle: "Повторить", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        edit.addItem(withTitle: "Вырезать", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Скопировать", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Вставить", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Выбрать все", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        let editItem = NSMenuItem()
        editItem.submenu = edit
        main.addItem(editItem)

        return main
    }
}

@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()

    @Published private(set) var isRecording = false
    @Published private(set) var lastError: String?
    @Published private(set) var isModelReady = false
    @Published private(set) var shortcutState: ShortcutListenerState = .idle
    @Published private(set) var cleanupStatus: CleanupStatus = .idle
    /// 0…1 при скачивании Parakeet; nil — нет активного прогресса.
    @Published private(set) var modelDownloadProgress: Double?
    @Published private(set) var modelPhase: String?

    private let shortcut = ShortcutMonitor()
    private let audio = AudioCapture()
    private let speech = SpeechEngine()
    private let parakeet = ParakeetEngine()
    private let tinyasr = TinyAsrEngine()
    private let hud = HUDController.shared
    private var sessionID: UInt64 = 0
    private var sessionEngine = Engine.apple
    private var pendingAsrMs: Double = 0

    private enum Engine {
        case apple
        case tinyasr
        case parakeet

        init(_ choice: SpeechModelChoice) {
            switch choice {
            case .apple: self = .apple
            case .tinyasr: self = .tinyasr
            case .parakeetV3, .parakeetUltra: self = .parakeet
            }
        }
    }

    private init() {}

    func start() {
        SoundPlayer.shared.prepare()
        CommandVKeyCache.shared.start()
        hud.prepare()
        refreshSpeechModel()

        shortcut.onStart = { [weak self] in
            Task { @MainActor in self?.beginDictation() }
        }
        shortcut.onFinish = { [weak self] in
            Task { @MainActor in self?.finishDictation() }
        }
        shortcut.onCancel = { [weak self] in
            Task { @MainActor in self?.cancelDictation() }
        }
        shortcut.onStateChange = { [weak self] state in
            Task { @MainActor in
                guard let self else { return }
                self.shortcutState = state
                Permissions.shared.refresh()
            }
        }
        shortcut.start()

        // Во время записи только волна; partial transcript не показываем и не вставляем.
        speech.onUpdate = nil
        parakeet.onUpdate = nil
        tinyasr.onUpdate = nil

        UpdateService.shared.startIfNeeded()
    }

    func refreshSpeechModel() {
        Task { [weak self] in
            guard let self else { return }
            let settings = SettingsStore.shared
            settings.normalizeModelChoice()
            SoundPlayer.shared.prepare()
            isModelReady = false
            clearModelProgress(phase: "Готовлю модель…")
            switch Engine(settings.modelChoice) {
            case .parakeet:
                if let version = settings.modelChoice.parakeetVersion {
                    parakeet.setVersion(version)
                }
                observeParakeetDownload(title: "Parakeet")
                modelPhase = "Загружаю Parakeet…"
                do {
                    try await parakeet.ensureModel()
                    modelPhase = "Грею Parakeet…"
                    await parakeet.prepare()
                } catch {
                    fallBackToApple(after: error)
                    return
                }
            case .tinyasr:
                modelPhase = "Запускаю tinyasr…"
                do {
                    try await tinyasr.ensureRunning()
                } catch {
                    fallBackToApple(after: error)
                    return
                }
            case .apple:
                modelPhase = "Готовлю Apple Speech…"
                try? await speech.ensureModel(for: settings.locale)
                await speech.prepare(locale: settings.locale)
            }
            markModelReady()
        }
    }

    /// Скачать/поставить запасную модель и сделать её доступной для выбора.
    func installSpareModel(_ choice: SpeechModelChoice) {
        guard choice.isSpare else { return }
        Task { [weak self] in
            guard let self else { return }
            let settings = SettingsStore.shared
            isModelReady = false
            clearModelProgress()
            lastError = nil
            do {
                if choice == .tinyasr {
                    modelPhase = "Ставлю tinyasr…"
                    try await tinyasr.ensureRunning()
                } else if let version = choice.parakeetVersion {
                    parakeet.setVersion(version)
                    observeParakeetDownload(title: choice.shortTitle)
                    modelPhase = "Скачиваю \(choice.shortTitle)…"
                    try await parakeet.ensureModel()
                    await parakeet.prepare()
                } else {
                    return
                }
                settings.markSpareEnabled(choice)
                settings.useModel(choice)
                markModelReady()
            } catch {
                lastError = error.localizedDescription
                clearModelProgress()
                isModelReady = settings.selectableModels.contains(settings.modelChoice)
                if !isModelReady {
                    settings.modelChoice = .apple
                    refreshSpeechModel()
                }
            }
        }
    }

    private func observeParakeetDownload(title: String) {
        parakeet.onDownloadProgress = { [weak self] fraction in
            Task { @MainActor in
                self?.modelDownloadProgress = fraction
                self?.modelPhase = fraction < 1
                    ? String(format: "Скачиваю %@… %.0f%%", title, fraction * 100)
                    : "Грею \(title)…"
            }
        }
    }

    private func clearModelProgress(phase: String? = nil) {
        modelDownloadProgress = nil
        modelPhase = phase
    }

    private func markModelReady() {
        modelDownloadProgress = nil
        modelPhase = nil
        isModelReady = true
    }

    private func fallBackToApple(after error: Error) {
        lastError = error.localizedDescription
        clearModelProgress()
        isModelReady = false
        SettingsStore.shared.modelChoice = .apple
    }

    func beginDictation() {
        let permissions = Permissions.shared
        let settings = SettingsStore.shared
        permissions.refresh()
        let speechOK = settings.modelChoice == .apple ? permissions.snapshot.speech : true
        guard permissions.snapshot.microphone && speechOK && permissions.snapshot.accessibility else {
            appLogger.notice("beginDictation: waiting for permissions \(String(describing: permissions.snapshot))")
            lastError = "Сначала разрешите доступ в окне Dictr → Диктовка"
            permissions.guideIfNeeded(for: settings.modelChoice)
            return
        }
        guard !isRecording else { return }

        let engine = Engine(settings.modelChoice)
        let tinyLanguage = TinyAsrEngine.languageCode(for: settings.locale, languageID: settings.languageID)
        if engine == .tinyasr && tinyLanguage == nil {
            lastError = "tinyasr распознаёт русский, английский и украинский — выберите один из них в настройках"
            return
        }

        sessionID += 1
        let currentSession = sessionID
        sessionEngine = engine
        CleanupCoordinator.shared.cancel()
        cleanupStatus = .idle
        if engine == .tinyasr { tinyasr.begin() }
        isRecording = true
        lastError = nil
        SettingsStoreSnapshot.soundsEnabled = SettingsStore.shared.soundsEnabled
        SettingsStoreSnapshot.soundVolume = SettingsStore.shared.soundVolume
        audio.preferredDeviceID = MicrophoneStore.shared.preferredID

        do {
            try audio.start { [weak self] samples in
                guard let self else { return }
                switch engine {
                case .parakeet: self.parakeet.append(samples)
                case .tinyasr: self.tinyasr.append(samples)
                case .apple: self.speech.append(samples)
                }
                // Meter на аудиопотоке (как DictationMeter в Dictator) — волна читает его в display link.
                HUDController.meter.ingest(samples, endingAt: DictationClock.now())
            }
        } catch {
            isRecording = false
            shortcut.setRecording(false)
            lastError = error.localizedDescription
            hud.cancelled()
            return
        }

        hud.started()
        if SettingsStore.shared.soundsEnabled { SoundPlayer.shared.play("start") }

        let locale = settings.locale
        Task {
            do {
                switch engine {
                case .parakeet: try await parakeet.start()
                case .tinyasr: try await tinyasr.start(language: tinyLanguage ?? "auto")
                case .apple: try await speech.start(locale: locale)
                }
            } catch {
                appLogger.error("engine start failed: \(error.localizedDescription)")
                await MainActor.run {
                    guard self.sessionID == currentSession else { return }
                    self.lastError = error.localizedDescription
                    self.cancelDictation()
                }
            }
        }
    }

    func finishDictation() {
        guard isRecording else { return }
        isRecording = false
        shortcut.setRecording(false)
        audio.stop()
        let currentSession = sessionID
        // sessionID = liveSession в HUD (как id сессии в Dictator), иначе pill не скроется.
        hud.submitted(job: currentSession)
        if SettingsStore.shared.soundsEnabled { SoundPlayer.shared.play("stop") }

        let engine = sessionEngine
        let modelTitle = SettingsStore.shared.modelChoice.shortTitle
        let asrStarted = CFAbsoluteTimeGetCurrent()
        Task {
            do {
                let text = try await FinishTimeout.run { () async throws -> String in
                    switch engine {
                    case .parakeet: return try await self.parakeet.finish()
                    case .tinyasr: return try await self.tinyasr.finish()
                    case .apple: return try await self.speech.finish()
                    }
                }
                let asrMs = (CFAbsoluteTimeGetCurrent() - asrStarted) * 1000
                appLogger.notice("dictation finished: \(text.count) chars, model=\(modelTitle), asr=\(Int(asrMs))ms")
                await MainActor.run {
                    guard self.sessionID == currentSession else { return }
                    self.pendingAsrMs = asrMs
                    self.deliver(text, session: currentSession, modelTitle: modelTitle)
                }
            } catch {
                await MainActor.run {
                    guard self.sessionID == currentSession else { return }
                    if !error.localizedDescription.contains("Речь не распознана") {
                        self.lastError = error.localizedDescription
                    }
                    self.hud.failed(job: currentSession)
                }
            }
        }
    }

    private func deliver(_ text: String, session: UInt64, modelTitle: String) {
        let settings = SettingsStore.shared
        let snapshot = settings.cleanupSnapshot()
        let mode = settings.cleanupMode
        let asrMs = pendingAsrMs
        let willReviseInPlace = snapshot.enabled && mode == .insertThenRevise

        CleanupCoordinator.shared.handle(
            session: session,
            raw: text,
            settings: snapshot,
            mode: mode,
            paste: { [weak self] pasteText, _ in
                let pasteStarted = CFAbsoluteTimeGetCurrent()
                TextInserter.shared.paste(pasteText) { _ in
                    let pasteMs = (CFAbsoluteTimeGetCurrent() - pasteStarted) * 1000
                    Task { @MainActor in
                        guard let self, self.sessionID == session else { return }
                        HistoryStore.shared.record(pasteText, model: modelTitle)
                        LatencyStore.shared.record(asrMs: asrMs, pasteMs: pasteMs, cleanupMs: nil)
                        if willReviseInPlace {
                            self.hud.completed(job: session, message: "Вставлено · ИИ правит…")
                        } else if snapshot.enabled {
                            self.hud.completed(job: session, message: "Вставлено")
                        } else {
                            self.hud.completed(job: session)
                        }
                    }
                }
            },
            onStatus: { [weak self] status in
                Task { @MainActor in
                    guard let self else { return }
                    self.cleanupStatus = status
                    switch status {
                    case .running:
                        break
                    case .revised(let seconds):
                        LatencyStore.shared.attachCleanup(ms: seconds * 1000)
                        self.hud.completed(job: session, message: "ИИ исправил")
                        if SettingsStoreSnapshot.soundsEnabled { SoundPlayer.shared.play("stop") }
                    case .unchanged(let seconds):
                        LatencyStore.shared.attachCleanup(ms: seconds * 1000)
                        self.hud.completed(job: session, message: "ИИ: без правок")
                    case .skipped(let reason):
                        self.hud.completed(job: session, message: "ИИ: \(reason)")
                    case .failed(let reason):
                        self.lastError = reason
                        self.hud.completed(job: session, message: "ИИ ошибка")
                    case .idle:
                        break
                    }
                }
            }
        )
    }

    /// Повторная AI-правка последней фразы из истории и вставка результата.
    func recleanLatest() {
        guard let latest = HistoryStore.shared.latest else {
            lastError = "Нет сохранённой фразы"
            return
        }
        let settings = SettingsStore.shared
        var snapshot = settings.cleanupSnapshot()
        guard snapshot.enabled else {
            lastError = "Включите «Обработка с ИИ» в настройках"
            SettingsWindowController.shared.show(.dictation)
            return
        }
        snapshot.enabled = true
        sessionID += 1
        let session = sessionID
        cleanupStatus = .running
        CleanupCoordinator.shared.handle(
            session: session,
            raw: latest.text,
            settings: snapshot,
            mode: .cleanThenPaste,
            paste: { [weak self] pasteText, _ in
                TextInserter.shared.paste(pasteText) { _ in
                    Task { @MainActor in
                        guard let self else { return }
                        HistoryStore.shared.record(pasteText, model: latest.model)
                        self.hud.completed(job: session, message: "Исправлено")
                    }
                }
            },
            onStatus: { [weak self] status in
                Task { @MainActor in
                    self?.cleanupStatus = status
                    if case .failed(let reason) = status {
                        self?.lastError = reason
                    }
                }
            }
        )
    }

    func cancelDictation() {
        guard isRecording else { return }
        isRecording = false
        sessionID += 1
        shortcut.setRecording(false)
        audio.stop()
        CleanupCoordinator.shared.cancel()
        cleanupStatus = .idle
        hud.cancelled()
        if SettingsStore.shared.soundsEnabled { SoundPlayer.shared.play("cancel") }
        let engine = sessionEngine
        Task {
            switch engine {
            case .parakeet: await parakeet.cancel()
            case .tinyasr: await tinyasr.cancel()
            case .apple: await speech.cancel()
            }
        }
    }

    /// Запускает новый экземпляр приложения и завершает текущий.
    func relaunch() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = ["-n", Bundle.main.bundlePath]
        do {
            try process.run()
            NSApp.terminate(nil)
        } catch {
            lastError = error.localizedDescription
        }
    }
}
