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

    var title: String {
        switch self {
        case .apple: return "Apple Speech (встроенная)"
        case .tinyasr: return "tinyasr (русский, английский, украинский)"
        case .parakeetV3: return "Parakeet v3 (многоязычная)"
        case .parakeetUltra: return "Parakeet Ultra (точнее, многоязычная)"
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
        case .apple: return "Системная модель Apple, работает на устройстве"
        case .tinyasr: return "Точная модель для русского, английского и украинского, ~40 МБ внутри Dictr, работает на процессоре"
        case .parakeetV3: return "Быстрое локальное распознавание на Neural Engine (~600 МБ)"
        case .parakeetUltra: return "Повышенная точность на Neural Engine (~600 МБ)"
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
        modelChoice = defaults.string(forKey: "modelChoice").flatMap(SpeechModelChoice.init(rawValue:)) ?? .apple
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
                if SMAppService.mainApp.status != .enabled {
                    try SMAppService.mainApp.register()
                }
            } else if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            // При запуске из временной папки без подписи регистрация может быть отклонена —
            // не сбрасываем выбор пользователя, просто логируем в консоль.
            NSLog("Dictr: SMAppService error: \(error.localizedDescription)")
        }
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
