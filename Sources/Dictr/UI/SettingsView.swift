import AppKit
import DictrCore
import ServiceManagement
import SwiftUI

struct HomePage: View {
    @EnvironmentObject private var settings: SettingsStore
    @EnvironmentObject private var permissions: Permissions
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var navigation: SettingsNavigation

    private var status: DictrStatus {
        DictrStatus.make(model: model, permissions: permissions, settings: settings)
    }

    var body: some View {
        SettingsPage {
            PageHeader(icon: "house.fill", title: "Dictr", subtitle: "Зажмите ⌥ в любом приложении, скажите — и текст появится у курсора.")

            SettingsCard {
                HStack(spacing: 14) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 64, height: 64)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            StatusDot(color: status.color, busy: status.busy)
                            Text(status.title)
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(DictrTheme.text)
                        }
                        Text(status.detail)
                            .font(.dictrCallout)
                            .foregroundStyle(DictrTheme.secondary)
                    }
                    Spacer()
                    if status.kind == .needsPermissions {
                        Button("Выдать разрешения") { navigation.section = .dictation }
                            .buttonStyle(PillButtonStyle(primary: true))
                    }
                }
                .padding(.horizontal, DictrTheme.rowPadH)
                .padding(.vertical, 14)
            }

            SectionCaption(text: "Как пользоваться")
            SettingsCard {
                SettingsRow(icon: "hand.tap.fill", title: "Удерживайте ⌥ и говорите", subtitle: "Отпустите ⌥ — текст вставится в активное поле") {
                    KeycapPill(text: "⌥")
                }
                RowDivider()
                SettingsRow(icon: "hand.raised.fill", title: "Дважды нажмите ⌥ — запись без удержания", subtitle: "Следующее нажатие ⌥ завершает диктовку") {
                    KeycapPill(text: "⌥ ⌥")
                }
                RowDivider()
                SettingsRow(icon: "xmark.circle.fill", title: "Отмена", subtitle: "Сбрасывает запись без вставки") {
                    KeycapPill(text: "esc")
                }
            }

            SectionCaption(text: "Запуск")
            SettingsCard {
                SettingsRow(
                    icon: "power",
                    title: "Открывать при входе в систему",
                    subtitle: "Dictr сам стартует после входа в macOS и сидит в строке меню"
                ) {
                    DictrToggle(isOn: $settings.launchAtLogin)
                }
                .onChange(of: settings.launchAtLogin) { _, enabled in
                    if enabled, SMAppService.mainApp.status == .requiresApproval {
                        SMAppService.openSystemSettingsLoginItems()
                    }
                }
            }

            SectionNote(text: "Речь превращается в текст на этом Mac, звук никуда не отправляется.")
        }
    }
}

struct UpdatesPage: View {
    @EnvironmentObject private var settings: SettingsStore
    @ObservedObject private var updater = UpdateService.shared

    private var installedVersion: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"
        return "\(version) (\(build))"
    }

    private var statusSubtitle: String {
        switch updater.status {
        case .idle: return "Можно проверить вручную или оставить фоновую проверку"
        case .checking: return "Проверяю GitHub Releases…"
        case .upToDate: return "У вас актуальная версия"
        case .available(let info): return "Доступна \(info.version) — можно установить"
        case .downloading(let p): return String(format: "Скачиваю установщик… %.0f%%", p * 100)
        case .installing: return "Устанавливаю и перезапущу Dictr…"
        case .failed(let reason): return reason
        }
    }

    var body: some View {
        SettingsPage {
            PageHeader(
                icon: "arrow.down.circle",
                title: "Обновления",
                subtitle: "Установщик всегда берётся из GitHub Releases."
            )

            SettingsCard {
                SettingsRow(
                    icon: "app.badge",
                    title: "Установленная версия",
                    subtitle: installedVersion
                )
                RowDivider()
                SettingsRow(
                    icon: "arrow.triangle.2.circlepath",
                    title: "Статус",
                    subtitle: statusSubtitle
                ) {
                    statusAccessory
                }
            }

            SectionCaption(text: "Автоматически")
            SettingsCard {
                SettingsRow(
                    icon: "arrow.down.circle",
                    title: "Проверять обновления",
                    subtitle: "Dictr сам узнает о новой версии. Установка — только по вашей кнопке «Установить»."
                ) {
                    DictrToggle(isOn: $settings.autoUpdateEnabled)
                }
                .onChange(of: settings.autoUpdateEnabled) { _, enabled in
                    if enabled { Task { await UpdateService.shared.check(interactive: false) } }
                }
            }

            SectionNote(text: "Установка не перезапускает Dictr сама по себе, пока вы не нажмёте «Установить». DMG — с github.com/Coderok-ru/Dictr/releases.")
        }
    }

    @ViewBuilder
    private var statusAccessory: some View {
        switch updater.status {
        case .available:
            Button("Установить") {
                Task { await UpdateService.shared.installAvailable() }
            }
            .buttonStyle(PillButtonStyle(primary: true))
        case .downloading, .installing, .checking:
            ProgressView()
                .controlSize(.small)
        default:
            Button("Проверить") {
                Task { await UpdateService.shared.check(interactive: true) }
            }
            .buttonStyle(PillButtonStyle())
        }
    }
}

struct DictationPage: View {
    @EnvironmentObject private var settings: SettingsStore
    @EnvironmentObject private var permissions: Permissions
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var microphones = MicrophoneStore.shared
    @State private var apiKeyDraft = ""
    @State private var connectionTest: ConnectionTestState = .idle

    var body: some View {
        SettingsPage {
            PageHeader(icon: "waveform", title: "Диктовка", subtitle: "Зажмите сочетание в любом приложении, говорите и отпустите.")

            if model.shortcutState == .failed || model.shortcutState == .needsAccessibility {
                SettingsCard {
                    SettingsRow(
                        icon: "exclamationmark.triangle.fill",
                        title: model.shortcutState == .needsAccessibility
                            ? "Нужен Универсальный доступ"
                            : "Сочетание ⌥ ещё не подхватилось",
                        subtitle: model.shortcutState == .needsAccessibility
                            ? "Включите Dictr в списке ниже — перезапуск не нужен."
                            : "Dictr пробует снова сам. Обычно хватает тумблера Универсального доступа."
                    ) {
                        Button("Открыть список") { permissions.requestAccessibility() }
                            .buttonStyle(PillButtonStyle(primary: true))
                    }
                }
            }

            if !permissions.snapshot.isReady(for: settings.modelChoice) {
                SectionCaption(text: "Нужны разрешения")
                PermissionsCard()
            }

            SectionCaption(text: "Сочетание")
            SettingsCard {
                SettingsRow(icon: "keyboard", title: "Сочетание", subtitle: "Работает в любом приложении. ⌥+Tab и ⌥+буква остаются обычными сочетаниями.") {
                    KeycapPill(text: "⌥ Option")
                }
                RowDivider()
                SettingsRow(icon: "hand.tap.fill", title: "Режим", subtitle: "Удерживайте, чтобы говорить. Двойное нажатие — запись без удержания.") {
                    Text("Удерживать")
                        .font(.dictrBody)
                        .foregroundStyle(DictrTheme.secondary)
                }
                RowDivider()
                SettingsRow(icon: "xmark.circle.fill", title: "Отмена", subtitle: "Сбрасывает запись без вставки") {
                    KeycapPill(text: "esc")
                }
            }

            SectionCaption(text: "Речь")
            SettingsCard {
                SettingsRow(icon: "text.bubble.fill", title: "Сейчас", subtitle: modelSubtitle) {
                    if settings.selectableModels.count > 1 {
                        MenuPill(
                            title: settings.modelChoice.shortTitle,
                            options: settings.selectableModels.map { ($0, $0.title) },
                            selection: $settings.modelChoice
                        )
                    } else {
                        Text("Apple · основная")
                            .font(.dictrBody)
                            .foregroundStyle(DictrTheme.secondary)
                    }
                }
                if let progress = model.modelDownloadProgress {
                    ProgressView(value: progress)
                        .progressViewStyle(.linear)
                        .padding(.horizontal, DictrTheme.rowPadH)
                        .padding(.bottom, 10)
                }
                RowDivider()
                SettingsRow(icon: "globe", title: "Язык", subtitle: tinyLanguageWarning) {
                    MenuPill(
                        title: settings.languageTitle,
                        options: DictationLanguage.all.map { ($0.id, $0.title) },
                        selection: $settings.languageID
                    )
                }
                RowDivider()
                SettingsRow(icon: "mic.fill", title: "Микрофон", subtitle: "Какой вход слушать во время ⌥") {
                    MenuPill(
                        title: microphones.preferredTitle,
                        options: microphones.devices.map { ($0.id, $0.name) },
                        selection: $microphones.preferredID
                    )
                }
            }
            .onChange(of: settings.modelChoice) { _, _ in model.refreshSpeechModel() }
            .onChange(of: settings.languageID) { _, _ in model.refreshSpeechModel() }
            .onAppear { microphones.refresh() }

            SectionCaption(text: "Запасные модели")
            SettingsCard {
                ForEach(SpeechModelChoice.spareCases) { spare in
                    if spare != SpeechModelChoice.spareCases.first {
                        RowDivider()
                    }
                    SpareModelRow(choice: spare)
                }
            }

            SectionCaption(text: "После диктовки")
            SectionNote(text: "ИИ не диктует за вас: сначала появляется сырой текст, затем модель только правит грамматику и оговорки. Если фраза уже нормальная — текст не меняется, но статус покажет «правок не нужно».")
            SettingsCard {
                SettingsRow(
                    icon: "wand.and.stars",
                    title: "Обработка с ИИ",
                    subtitle: cleanupSubtitle
                ) {
                    DictrToggle(isOn: $settings.cleanupEnabled)
                }
                if settings.cleanupEnabled {
                    RowDivider()
                    SettingsRow(icon: "cloud", title: "Провайдер", subtitle: "OpenAI-compatible endpoint") {
                        MenuPill(
                            title: settings.cleanupProvider.title,
                            options: CleanupProviderPreset.allCases.map { ($0, $0.title) },
                            selection: $settings.cleanupProvider
                        )
                    }
                    .onChange(of: settings.cleanupProvider) { _, preset in
                        settings.applyCleanupProvider(preset)
                    }
                    RowDivider()
                    SettingsRow(icon: "link", title: "Base URL", subtitle: settings.cleanupBaseURL) {
                        EmptyView()
                    }
                    TextField("https://openrouter.ai/api/v1", text: $settings.cleanupBaseURL)
                        .textFieldStyle(.roundedBorder)
                        .font(.dictrCallout)
                        .padding(.horizontal, DictrTheme.rowPadH)
                        .padding(.bottom, 8)
                    SettingsRow(icon: "cpu", title: "Модель", subtitle: "Быстрые flash/mini/lite") {
                        EmptyView()
                    }
                    TextField("google/gemini-2.5-flash-lite", text: $settings.cleanupModel)
                        .textFieldStyle(.roundedBorder)
                        .font(.dictrCallout)
                        .padding(.horizontal, DictrTheme.rowPadH)
                        .padding(.bottom, 8)
                    SettingsRow(icon: "key.fill", title: "API-ключ", subtitle: keySubtitle) {
                        EmptyView()
                    }
                    SecureField(settings.cleanupProvider.allowsEmptyKey ? "необязательно для Ollama" : "ключ провайдера", text: $apiKeyDraft)
                        .textFieldStyle(.roundedBorder)
                        .font(.dictrCallout)
                        .padding(.horizontal, DictrTheme.rowPadH)
                        .padding(.bottom, 8)
                        .onAppear { apiKeyDraft = settings.cleanupAPIKey }
                        .onChange(of: apiKeyDraft) { _, value in
                            settings.cleanupAPIKey = value
                            connectionTest = .idle
                        }
                    RowDivider()
                    SettingsRow(
                        icon: connectionTestIcon,
                        title: "Подключение",
                        subtitle: connectionTestSubtitle
                    ) {
                        HStack(spacing: 8) {
                            if case .ok = connectionTest {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.system(size: 18, weight: .semibold))
                                    .foregroundStyle(DictrTheme.green)
                                    .accessibilityLabel("Тест прошёл")
                            } else if case .failed = connectionTest {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 18, weight: .semibold))
                                    .foregroundStyle(DictrTheme.red)
                                    .accessibilityLabel("Тест не прошёл")
                            }
                            if case .testing = connectionTest {
                                ProgressView()
                                    .controlSize(.small)
                            } else {
                                Button("Проверить") {
                                    Task { await runConnectionTest() }
                                }
                                .buttonStyle(PillButtonStyle(primary: true))
                                .disabled(connectionTestBlocked)
                            }
                        }
                    }
                    if case .ok(let detail) = connectionTest {
                        ConnectionTestBanner(kind: .ok, text: "Тест прошёл · \(detail)")
                    } else if case .failed(let reason) = connectionTest {
                        ConnectionTestBanner(kind: .failed, text: reason)
                    }
                    RowDivider()
                    SettingsRow(icon: "arrow.triangle.2.circlepath", title: "Режим", subtitle: settings.cleanupMode.subtitle) {
                        MenuPill(
                            title: settings.cleanupMode.title,
                            options: CleanupMode.allCases.map { ($0, $0.title) },
                            selection: $settings.cleanupMode
                        )
                    }
                }
            }
            .onChange(of: settings.cleanupBaseURL) { _, _ in connectionTest = .idle }
            .onChange(of: settings.cleanupModel) { _, _ in connectionTest = .idle }
            .onChange(of: settings.cleanupProvider) { _, _ in connectionTest = .idle }

            SectionCaption(text: "Обратная связь")
            SettingsCard {
                SettingsRow(icon: "speaker.wave.2.fill", title: "Звуки", subtitle: "Мягкий сигнал старта, стопа и отмены") {
                    DictrToggle(isOn: $settings.soundsEnabled)
                }
                if settings.soundsEnabled {
                    RowDivider()
                    SettingsRow(icon: "speaker.wave.1.fill", title: "Громкость", subtitle: "\(Int(settings.soundVolume * 100))%") {
                        Slider(value: $settings.soundVolume, in: 0...1, step: 0.05)
                            .frame(width: 120)
                    }
                }
            }
            .onChange(of: settings.soundsEnabled) { _, value in SettingsStoreSnapshot.soundsEnabled = value }

            SectionNote(text: settings.cleanupEnabled
                ? "Распознавание локальное. При включённой обработке текст уходит на указанный сервер только для правки."
                : "Речь превращается в текст на этом Mac, звук никуда не отправляется. Прежний буфер обмена восстанавливается после вставки.")
        }
        .onAppear {
            SettingsStoreSnapshot.soundsEnabled = settings.soundsEnabled
            SettingsStoreSnapshot.soundVolume = settings.soundVolume
        }
    }

    private var tinyLanguageWarning: String? {
        guard settings.modelChoice == .tinyasr,
              TinyAsrEngine.languageCode(for: settings.locale, languageID: settings.languageID) == nil else { return nil }
        return "tinyasr распознаёт только русский, английский и украинский"
    }

    private var modelSubtitle: String {
        if let phase = model.modelPhase, !model.isModelReady {
            return phase
        }
        if settings.modelChoice == .apple {
            return "Основная модель Apple. Запасные ставятся ниже — по желанию."
        }
        return settings.modelChoice.subtitle
    }

    private var cleanupSubtitle: String {
        switch model.cleanupStatus {
        case .idle:
            return "После вставки правит грамматику и оговорки, смысл не переписывает"
        case .running:
            return "Сейчас правит последнюю фразу…"
        case .unchanged(let s):
            return String(format: "Последний раз: правок не нужно (%.1f с)", s)
        case .revised(let s):
            return String(format: "Последний раз: текст исправлен (%.1f с)", s)
        case .skipped(let reason):
            return "Последний раз пропуск: \(reason)"
        case .failed(let reason):
            return "Последняя ошибка: \(reason)"
        }
    }

    private var keySubtitle: String {
        settings.cleanupAPIKey.isEmpty
            ? (settings.cleanupProvider.allowsEmptyKey ? "Ключ не нужен" : "Нужен для запросов")
            : "Сохранён в Keychain"
    }

    private var connectionTestIcon: String {
        switch connectionTest {
        case .idle: return "antenna.radiowaves.left.and.right"
        case .testing: return "arrow.triangle.2.circlepath"
        case .ok: return "checkmark.seal.fill"
        case .failed: return "exclamationmark.triangle.fill"
        }
    }

    private var connectionTestSubtitle: String {
        switch connectionTest {
        case .idle:
            return "Короткий запрос к endpoint — результат сразу под строкой"
        case .testing:
            return "Стучусь к серверу…"
        case .ok:
            return "Сервер ответил, модель доступна"
        case .failed:
            return "Не удалось достучаться — смотрите причину ниже"
        }
    }

    private var connectionTestBlocked: Bool {
        if case .testing = connectionTest { return true }
        if settings.cleanupBaseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
        if settings.cleanupModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
        if settings.cleanupAPIKey.isEmpty, !settings.cleanupProvider.allowsEmptyKey { return true }
        return false
    }

    @MainActor
    private func runConnectionTest() async {
        connectionTest = .testing
        settings.cleanupAPIKey = apiKeyDraft
        let snapshot = settings.cleanupSnapshot()
        let started = Date()
        do {
            let client = CleanupClient(
                baseURL: snapshot.baseURL,
                apiKey: snapshot.apiKey.isEmpty ? "ollama" : snapshot.apiKey,
                model: snapshot.model,
                timeout: min(snapshot.timeout, 20),
                usePrediction: false
            )
            try await client.testConnection()
            let ms = Date().timeIntervalSince(started) * 1000
            connectionTest = .ok(String(format: "%.0f мс", ms))
            if SettingsStoreSnapshot.soundsEnabled {
                SoundPlayer.shared.play("stop")
            }
        } catch {
            connectionTest = .failed(error.localizedDescription)
            if SettingsStoreSnapshot.soundsEnabled {
                SoundPlayer.shared.play("cancel")
            }
        }
    }
}

private enum ConnectionTestState: Equatable {
    case idle
    case testing
    case ok(String)
    case failed(String)
}

private struct ConnectionTestBanner: View {
    enum Kind { case ok, failed }
    let kind: Kind
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: kind == .ok ? "checkmark.circle.fill" : "xmark.octagon.fill")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(kind == .ok ? DictrTheme.green : DictrTheme.red)
            Text(kind == .ok ? "Тест прошёл" : "Тест не прошёл")
                .font(.dictrSubheadline)
                .foregroundStyle(kind == .ok ? DictrTheme.green : DictrTheme.red)
            Text(text)
                .font(.dictrCallout)
                .foregroundStyle(DictrTheme.text)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, DictrTheme.rowPadH)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            (kind == .ok ? DictrTheme.green : DictrTheme.red).opacity(0.12)
        )
    }
}

private struct SpareModelRow: View {
    let choice: SpeechModelChoice
    @EnvironmentObject private var settings: SettingsStore
    @EnvironmentObject private var model: AppModel

    private var isSelected: Bool { settings.modelChoice == choice }
    private var isEnabled: Bool { settings.isSpareEnabled(choice) }
    private var isBusy: Bool {
        model.modelDownloadProgress != nil || (model.modelPhase != nil && !model.isModelReady)
    }

    var body: some View {
        SettingsRow(icon: spareIcon, title: choice.title, subtitle: spareSubtitle) {
            accessory
        }
    }

    private var spareIcon: String {
        switch choice {
        case .tinyasr: return "cpu"
        case .parakeetV3, .parakeetUltra: return "bolt.horizontal.circle.fill"
        case .apple: return "text.bubble.fill"
        }
    }

    private var spareSubtitle: String {
        if isSelected, let phase = model.modelPhase, !model.isModelReady {
            return phase
        }
        guard isEnabled else { return choice.subtitle }
        return isSelected
            ? "Установлена · сейчас используется"
            : "Установлена · можно выбрать выше"
    }

    @ViewBuilder
    private var accessory: some View {
        if isSelected {
            Text("Используется")
                .font(.dictrBody)
                .foregroundStyle(DictrTheme.secondary)
        } else if isEnabled {
            Button("Выбрать") { settings.useModel(choice) }
                .buttonStyle(PillButtonStyle())
        } else {
            Button(choice.installButtonTitle) { model.installSpareModel(choice) }
                .buttonStyle(PillButtonStyle(primary: true))
                .disabled(isBusy)
        }
    }
}

private struct PermissionsCard: View {
    @EnvironmentObject private var permissions: Permissions
    @EnvironmentObject private var settings: SettingsStore

    var body: some View {
        SettingsCard {
            PermissionRow(
                icon: "mic.fill",
                title: "Микрофон",
                subtitle: "Чтобы Dictr слышал вас, пока зажата ⌥",
                granted: permissions.snapshot.microphone,
                actionTitle: "Разрешить"
            ) {
                Task { await permissions.requestMicrophone() }
            }
            if settings.modelChoice == .apple {
                RowDivider()
                PermissionRow(
                    icon: "text.bubble.fill",
                    title: "Распознавание речи",
                    subtitle: "Для модели Apple Speech",
                    granted: permissions.snapshot.speech,
                    actionTitle: "Разрешить"
                ) {
                    Task { await permissions.requestSpeech() }
                }
            }
            RowDivider()
            PermissionRow(
                icon: "accessibility",
                title: "Универсальный доступ",
                subtitle: "Включите тумблер Dictr в списке. После этого ⌥ заработает без перезапуска.",
                granted: permissions.snapshot.accessibility,
                actionTitle: "Открыть список"
            ) {
                permissions.requestAccessibility()
            }
        }
    }
}

private struct PermissionRow: View {
    let icon: String
    let title: String
    let subtitle: String
    let granted: Bool
    var actionTitle: String = "Разрешить"
    let action: () -> Void

    var body: some View {
        SettingsRow(icon: icon, title: title, subtitle: granted ? "Разрешено" : subtitle) {
            if granted {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 17))
                    .foregroundStyle(DictrTheme.text)
            } else {
                Button(actionTitle, action: action)
                    .buttonStyle(PillButtonStyle(primary: true))
            }
        }
    }
}

struct AboutPage: View {
    private var versionLabel: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"
        return "\(version) (\(build))"
    }

    var body: some View {
        SettingsPage {
            PageHeader(
                icon: "info.circle",
                title: "О программе",
                subtitle: "Что такое Dictr, откуда он и кто его делает"
            )

            SettingsCard {
                SettingsRow(
                    icon: "waveform",
                    title: "Dictr",
                    subtitle: "Локальная диктовка для Mac: зажмите ⌥ в любом приложении, скажите фразу — текст появится у курсора. Без окна в Dock, речь по умолчанию остаётся на устройстве."
                )
                RowDivider()
                SettingsRow(
                    icon: "app.badge",
                    title: "Версия",
                    subtitle: versionLabel
                )
            }

            SectionCaption(text: "Откуда")
            SettingsCard {
                SettingsRow(
                    icon: "arrow.triangle.branch",
                    title: "На основе Dictator",
                    subtitle: "Открытый Dictator от Telegram Messenger (MIT): тот же жест ⌥ и идея «текст у курсора». В Dictr — только диктовка, без агента, без Linux‑ВМ и без Telegram."
                ) {
                    Button("Dictator") { open("https://macos.telegram.org/dictator/") }
                        .buttonStyle(PillButtonStyle())
                }
                RowDivider()
                SettingsRow(
                    icon: "chevron.left.forwardslash.chevron.right",
                    title: "Исходники",
                    subtitle: "Код Dictr открыт на GitHub под MIT."
                ) {
                    Button("GitHub") { open("https://github.com/Coderok-ru/Dictr") }
                        .buttonStyle(PillButtonStyle())
                }
            }

            SectionCaption(text: "Для чего")
            SettingsCard {
                SettingsRow(
                    icon: "text.cursor",
                    title: "Писать голосом везде",
                    subtitle: "Мессенджеры, редакторы, браузер — Dictr вставляет текст туда, где стоит курсор. Удержание ⌥ записывает, отпускание вставляет; двойной ⌥ — запись без удержания."
                )
                RowDivider()
                SettingsRow(
                    icon: "lock.shield",
                    title: "Приватность по умолчанию",
                    subtitle: "Apple Speech, tinyasr и Parakeet работают на Mac. Облако нужно только если вы сами включите «Обработку с ИИ»."
                )
            }

            SectionCaption(text: "Автор")
            SettingsCard {
                SettingsRow(
                    icon: "person.fill",
                    title: "Андрей Любиченко",
                    subtitle: "Основатель Coderok, Санкт‑Петербург. В коммерческой разработке с 2015 года. Сайты, мобильные приложения, CRM и нативные Mac‑приложения на Swift — от идеи до продакшена."
                )
                RowDivider()
                SettingsRow(
                    icon: "building.2",
                    title: "Coderok",
                    subtitle: "Небольшая команда разработки: сайты, приложения и CRM. Работаем как ИП Любиченко Андрей Анатольевич."
                ) {
                    Button("coderok.ru") { open("https://coderok.ru") }
                        .buttonStyle(PillButtonStyle(primary: true))
                }
                RowDivider()
                SettingsRow(
                    icon: "envelope",
                    title: "Связь",
                    subtitle: "info@coderok.ru · Telegram @coderok_official · +7 (999) 221‑33‑83"
                ) {
                    Button("Написать") { open("mailto:info@coderok.ru") }
                        .buttonStyle(PillButtonStyle())
                }
            }

            SectionNote(text: "Сайт Dictr: coderok-ru.github.io/Dictr · Студия: coderok.ru")
        }
    }

    private func open(_ raw: String) {
        guard let url = URL(string: raw) else { return }
        NSWorkspace.shared.open(url)
    }
}
