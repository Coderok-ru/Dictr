import DictrCore
import FluidAudio
import Foundation
import ServiceManagement

enum SpeechModelChoice: String, CaseIterable, Identifiable {
    case apple
    case tinyasr
    case parakeetV3
    case parakeetUltra

    var id: String { rawValue }

    /// Запасная: ставится отдельно, в меню выбора появляется после установки.
    var isSpare: Bool { self != .apple }

    /// Все запасные модели (без основной Apple).
    static var spareCases: [SpeechModelChoice] { allCases.filter(\.isSpare) }

    var title: String {
        switch self {
        case .apple: return "Apple Speech"
        case .tinyasr: return "tinyasr"
        case .parakeetV3: return "Parakeet v3"
        case .parakeetUltra: return "Parakeet Ultra"
        }
    }

    var shortTitle: String {
        switch self {
        case .apple: return "Apple"
        case .tinyasr: return "tinyasr"
        case .parakeetV3: return "Parakeet v3"
        case .parakeetUltra: return "Parakeet Ultra"
        }
    }

    var subtitle: String {
        switch self {
        case .apple: return "Основная · системная модель Apple на устройстве"
        case .tinyasr: return "Запасная · русский, английский, украинский · уже внутри Dictr (~40 МБ)"
        case .parakeetV3: return "Запасная · многоязычная на Neural Engine · скачать ~600 МБ"
        case .parakeetUltra: return "Запасная · точнее, многоязычная на Neural Engine · скачать ~600 МБ"
        }
    }

    var installButtonTitle: String {
        switch self {
        case .apple: return ""
        case .tinyasr: return "Установить"
        case .parakeetV3, .parakeetUltra: return "Скачать"
        }
    }

    var parakeetVersion: AsrModelVersion? {
        switch self {
        case .apple, .tinyasr: return nil
        case .parakeetV3: return .v3
        case .parakeetUltra: return .ultra
        }
    }
}


struct DictationLanguage: Identifiable, Equatable {
    let id: String // BCP-47 или "auto"
    let title: String

    static let all: [DictationLanguage] = [
        DictationLanguage(id: "auto", title: "Как в системе"),
        DictationLanguage(id: "ru-RU", title: "Русский"),
        DictationLanguage(id: "en-US", title: "English (US)"),
        DictationLanguage(id: "en-GB", title: "English (UK)"),
        DictationLanguage(id: "uk-UA", title: "Українська"),
        DictationLanguage(id: "de-DE", title: "Deutsch"),
        DictationLanguage(id: "fr-FR", title: "Français"),
        DictationLanguage(id: "es-ES", title: "Español"),
        DictationLanguage(id: "it-IT", title: "Italiano"),
        DictationLanguage(id: "kk-KZ", title: "Қазақша"),
        DictationLanguage(id: "zh-CN", title: "中文"),
        DictationLanguage(id: "ja-JP", title: "日本語"),
    ]

    static func resolve(_ identifier: String) -> Locale {
        if identifier == "auto" {
            return Locale.current
        }
        return Locale(identifier: identifier)
    }
}

/// Минимальный набор настроек Dictr. Всё сохраняется в UserDefaults.
@MainActor
final class SettingsStore: ObservableObject {
    static let shared = SettingsStore()

    private let defaults = UserDefaults.standard

    @Published var modelChoice: SpeechModelChoice {
        didSet { defaults.set(modelChoice.rawValue, forKey: "modelChoice") }
    }

    /// Сырые id запасных моделей, которые пользователь уже поставил и может выбрать.
    @Published private(set) var enabledSpares: Set<String> {
        didSet { defaults.set(Array(enabledSpares).sorted(), forKey: "enabledSpares") }
    }

    /// Что можно выбрать прямо сейчас: Apple + установленные запасные.
    var selectableModels: [SpeechModelChoice] {
        [.apple] + SpeechModelChoice.spareCases.filter { isSpareEnabled($0) }
    }

    func isSpareEnabled(_ choice: SpeechModelChoice) -> Bool {
        !choice.isSpare || enabledSpares.contains(choice.rawValue)
    }

    func markSpareEnabled(_ choice: SpeechModelChoice) {
        guard choice.isSpare else { return }
        enabledSpares = enabledSpares.union([choice.rawValue])
    }

    func useModel(_ choice: SpeechModelChoice) {
        guard selectableModels.contains(choice) else { return }
        modelChoice = choice
    }

    /// Если сохранённая модель больше недоступна — возвращаем Apple.
    func normalizeModelChoice() {
        guard !selectableModels.contains(modelChoice) else { return }
        modelChoice = .apple
    }

    @Published var languageID: String {
        didSet { defaults.set(languageID, forKey: "languageID") }
    }

    @Published var soundsEnabled: Bool {
        didSet { defaults.set(soundsEnabled, forKey: "soundsEnabled") }
    }

    @Published var soundVolume: Double {
        didSet {
            defaults.set(soundVolume, forKey: "soundVolume")
            SettingsStoreSnapshot.soundVolume = soundVolume
        }
    }

    @Published var liveTextEnabled: Bool {
        didSet { defaults.set(liveTextEnabled, forKey: "liveTextEnabled") }
    }

    @Published var launchAtLogin: Bool {
        didSet { applyLaunchAtLogin() }
    }

    @Published var cleanupEnabled: Bool {
        didSet { defaults.set(cleanupEnabled, forKey: "cleanupEnabled") }
    }

    @Published var cleanupBaseURL: String {
        didSet { defaults.set(cleanupBaseURL, forKey: "cleanupBaseURL") }
    }

    @Published var cleanupModel: String {
        didSet { defaults.set(cleanupModel, forKey: "cleanupModel") }
    }

    @Published var cleanupMode: CleanupMode {
        didSet { defaults.set(cleanupMode.rawValue, forKey: "cleanupMode") }
    }

    @Published var cleanupProvider: CleanupProviderPreset {
        didSet { defaults.set(cleanupProvider.rawValue, forKey: "cleanupProvider") }
    }

    @Published var cleanupTimeout: Double {
        didSet { defaults.set(cleanupTimeout, forKey: "cleanupTimeout") }
    }

    @Published var autoUpdateEnabled: Bool {
        didSet { defaults.set(autoUpdateEnabled, forKey: "autoUpdateEnabled") }
    }

    private let keychainService = "app.dictr.cleanup"
    private let keychainAccount = "apiKey"

    var cleanupAPIKey: String {
        get { KeychainStore.get(service: keychainService, account: keychainAccount) ?? "" }
        set { KeychainStore.set(newValue, service: keychainService, account: keychainAccount) }
    }

    private init() {
        var spares = Set(defaults.stringArray(forKey: "enabledSpares") ?? [])
        // Уже скачанный Parakeet считаем установленным без повторной кнопки.
        for spare in SpeechModelChoice.spareCases {
            if let version = spare.parakeetVersion, ParakeetEngine.isCached(version) {
                spares.insert(spare.rawValue)
            }
        }
        enabledSpares = spares
        let saved = defaults.string(forKey: "modelChoice").flatMap(SpeechModelChoice.init(rawValue:)) ?? .apple
        let canUseSaved = saved == .apple || spares.contains(saved.rawValue)
        modelChoice = canUseSaved ? saved : .apple
        languageID = defaults.string(forKey: "languageID") ?? "auto"
        soundsEnabled = defaults.object(forKey: "soundsEnabled") as? Bool ?? true
        soundVolume = defaults.object(forKey: "soundVolume") as? Double ?? 0.45
        liveTextEnabled = false
        cleanupEnabled = defaults.bool(forKey: "cleanupEnabled")
        cleanupProvider = defaults.string(forKey: "cleanupProvider").flatMap(CleanupProviderPreset.init(rawValue:)) ?? .openrouter
        cleanupBaseURL = defaults.string(forKey: "cleanupBaseURL") ?? CleanupProviderPreset.openrouter.baseURL
        cleanupModel = defaults.string(forKey: "cleanupModel") ?? CleanupProviderPreset.openrouter.defaultModel
        cleanupMode = defaults.string(forKey: "cleanupMode").flatMap(CleanupMode.init(rawValue:)) ?? .insertThenRevise
        cleanupTimeout = defaults.object(forKey: "cleanupTimeout") as? Double ?? DictationCleanup.cloudTimeout
        if defaults.object(forKey: "autoUpdateEnabled") == nil {
            autoUpdateEnabled = true
            defaults.set(true, forKey: "autoUpdateEnabled")
        } else {
            autoUpdateEnabled = defaults.bool(forKey: "autoUpdateEnabled")
        }
        // Фоновое приложение: автозапуск включён по умолчанию при первом старте.
        if defaults.object(forKey: "launchAtLogin") == nil {
            launchAtLogin = true
            defaults.set(true, forKey: "launchAtLogin")
        } else {
            launchAtLogin = defaults.bool(forKey: "launchAtLogin")
        }
        SettingsStoreSnapshot.soundVolume = soundVolume
        // didSet не вызывается из init — регистрируем Login Item явно.
        applyLaunchAtLogin()
    }

    func applyCleanupProvider(_ preset: CleanupProviderPreset) {
        cleanupProvider = preset
        if preset != .custom {
            cleanupBaseURL = preset.baseURL
            if cleanupModel.isEmpty || CleanupProviderPreset.allCases.contains(where: { $0.defaultModel == cleanupModel }) {
                cleanupModel = preset.defaultModel
            }
        }
    }

    func cleanupSnapshot() -> CleanupSettingsSnapshot {
        CleanupSettingsSnapshot(
            enabled: cleanupEnabled,
            baseURL: cleanupBaseURL,
            apiKey: cleanupAPIKey,
            model: cleanupModel,
            timeout: cleanupTimeout,
            usePrediction: cleanupProvider == .openai || cleanupProvider == .openrouter,
            allowsEmptyKey: cleanupProvider.allowsEmptyKey
        )
    }

    func applyLaunchAtLogin() {
        do {
            if launchAtLogin {
                let status = SMAppService.mainApp.status
                if status != .enabled {
                    try SMAppService.mainApp.register()
                }
                // macOS 13+: после register иногда нужен тумблер в «Объекты входа».
                if SMAppService.mainApp.status == .requiresApproval {
                    SMAppService.openSystemSettingsLoginItems()
                }
            } else if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            // При запуске из временной папки без подписи регистрация может быть отклонена —
            // не сбрасываем выбор пользователя, просто логируем в консоль.
            NSLog("Dictr: SMAppService error: \(error.localizedDescription)")
            if launchAtLogin, SMAppService.mainApp.status == .requiresApproval {
                SMAppService.openSystemSettingsLoginItems()
            }
        }
        defaults.set(launchAtLogin, forKey: "launchAtLogin")
    }

    var locale: Locale {
        DictationLanguage.resolve(languageID)
    }

    var languageTitle: String {
        DictationLanguage.all.first { $0.id == languageID }?.title ?? languageID
    }

    var languageShortTitle: String {
        guard languageID != "auto" else { return "Авто" }
        return String(languageID.prefix(2)).uppercased()
    }
}
