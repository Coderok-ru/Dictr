import AppKit
import SwiftUI

enum SettingsSection: String, CaseIterable, Identifiable {
    case overview
    case dictation
    case updates
    case about

    var id: String { rawValue }

    var title: String {
        switch self {
        case .overview: return "Главная"
        case .dictation: return "Диктовка"
        case .updates: return "Обновления"
        case .about: return "О программе"
        }
    }

    var symbol: String {
        switch self {
        case .overview: return "house.fill"
        case .dictation: return "waveform"
        case .updates: return "arrow.down.circle"
        case .about: return "info.circle"
        }
    }

    static let groups: [(title: String?, sections: [SettingsSection])] = [
        (nil, [.overview, .dictation, .updates, .about]),
    ]
}

private struct SettingsSearchEntry: Identifiable {
    let title: String
    let section: SettingsSection
    let keywords: String

    var id: String { "\(section.rawValue).\(title)" }

    static let all: [SettingsSearchEntry] = SettingsSection.allCases.map {
        SettingsSearchEntry(title: $0.title, section: $0, keywords: "")
    } + [
        SettingsSearchEntry(title: "Открывать при входе в систему", section: .overview, keywords: "автозапуск запуск логин login"),
        SettingsSearchEntry(title: "Сочетание клавиш", section: .dictation, keywords: "option alt ⌥ клавиша удержание hotkey"),
        SettingsSearchEntry(title: "Модель распознавания", section: .dictation, keywords: "parakeet tinyasr apple speech движок engine запасная основная"),
        SettingsSearchEntry(title: "Запасные модели", section: .dictation, keywords: "скачать установить parakeet tinyasr"),
        SettingsSearchEntry(title: "Язык диктовки", section: .dictation, keywords: "language русский english"),
        SettingsSearchEntry(title: "Звуки", section: .dictation, keywords: "сигнал звук sound"),
        SettingsSearchEntry(title: "Обработка с ИИ", section: .dictation, keywords: "cleanup ai llm openrouter ключ правка"),
        SettingsSearchEntry(title: "Проверить подключение", section: .dictation, keywords: "тест connection api endpoint"),
        SettingsSearchEntry(title: "Микрофон", section: .dictation, keywords: "mic вход устройство"),
        SettingsSearchEntry(title: "Распознавание речи", section: .dictation, keywords: "speech разрешение"),
        SettingsSearchEntry(title: "Универсальный доступ", section: .dictation, keywords: "accessibility разрешение доступ"),
        SettingsSearchEntry(title: "Обновления", section: .updates, keywords: "update upgrade версия скачать"),
        SettingsSearchEntry(title: "Обновлять в фоне", section: .updates, keywords: "автообновление auto update"),
        SettingsSearchEntry(title: "О программе", section: .about, keywords: "about автор coderok dictator любиченко"),
        SettingsSearchEntry(title: "Автор", section: .about, keywords: "андрей любиченко coderok студия"),
    ]

    static func results(for query: String) -> [SettingsSearchEntry] {
        let words = query.lowercased().split(separator: " ").map(String.init)
        return all.filter { entry in
            let text = "\(entry.title) \(entry.section.title) \(entry.keywords)".lowercased()
            return words.allSatisfy { text.contains($0) }
        }
    }
}

@MainActor
final class SettingsNavigation: ObservableObject {
    @Published var section: SettingsSection = .overview
}

/// Главное окно Dictr: прозрачный заголовок, боковая колонка на материале `.sidebar` и страница справа.
@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    static let shared = SettingsWindowController()

    private var window: NSWindow?
    private let navigation = SettingsNavigation()

    func show(_ section: SettingsSection? = nil) {
        if let section {
            navigation.section = section
        }
        let window = self.window ?? makeWindow()
        self.window = window
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
    }

    private func makeWindow() -> NSWindow {
        let rect = NSRect(x: 0, y: 0, width: 880, height: 620)
        let window = NSWindow(
            contentRect: rect,
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: true
        )
        window.title = "Dictr"
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.minSize = NSSize(width: 760, height: 520)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.delegate = self
        let root = SettingsRootView()
            .environmentObject(navigation)
            .environmentObject(SettingsStore.shared)
            .environmentObject(Permissions.shared)
            .environmentObject(AppModel.shared)
        window.contentView = NSHostingView(rootView: root)
        window.center()
        window.setFrameAutosaveName("Dictr.main")
        return window
    }
}

private struct SidebarMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .sidebar
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

struct SettingsRootView: View {
    @EnvironmentObject private var navigation: SettingsNavigation
    @EnvironmentObject private var permissions: Permissions

    var body: some View {
        HStack(spacing: 0) {
            SettingsSidebar()
                .frame(width: 220)
                .background(SidebarMaterial())
            Rectangle()
                .fill(DictrTheme.separator)
                .frame(width: 1)
            Group {
                switch navigation.section {
                case .overview: HomePage()
                case .dictation: DictationPage()
                case .updates: UpdatesPage()
                case .about: AboutPage()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(DictrTheme.groupedBackground)
        }
        .ignoresSafeArea()
        .onAppear { permissions.refresh() }
        .onReceive(Timer.publish(every: 1.5, on: .main, in: .common).autoconnect()) { _ in
            permissions.refresh()
        }
    }
}

private struct SettingsSidebar: View {
    @EnvironmentObject private var navigation: SettingsNavigation
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var permissions: Permissions
    @EnvironmentObject private var settings: SettingsStore

    @State private var query = ""
    @State private var hovered: String?

    private var status: DictrStatus {
        DictrStatus.make(model: model, permissions: permissions, settings: settings)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            searchField
                .padding(.top, 38)
                .padding(.bottom, 6)
                .padding(.horizontal, 10)

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if query.trimmingCharacters(in: .whitespaces).isEmpty {
                        sections
                    } else {
                        searchResults
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 2)
            }

            statusCard
                .padding(.top, 8)
                .padding(.bottom, 10)
                .padding(.horizontal, 10)
        }
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(DictrTheme.secondary)
            TextField("Поиск", text: $query)
                .textFieldStyle(.plain)
                .font(.dictrBody)
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(DictrTheme.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 30)
        .background(DictrTheme.text.opacity(0.07), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private var sections: some View {
        ForEach(SettingsSection.groups, id: \.sections) { group in
            VStack(alignment: .leading, spacing: 2) {
                if let title = group.title {
                    Text(title)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(DictrTheme.secondary)
                        .padding(.top, 12)
                        .padding(.bottom, 4)
                        .padding(.horizontal, 8)
                }
                ForEach(group.sections) { section in
                    sidebarRow(section)
                }
            }
        }
    }

    private func sidebarRow(_ section: SettingsSection) -> some View {
        let selected = navigation.section == section
        return Button {
            navigation.section = section
        } label: {
            HStack(spacing: 8) {
                IconTile(symbol: section.symbol, size: 22, selected: selected)
                Text(section.title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(selected ? DictrTheme.accentText : DictrTheme.text)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if section == .dictation && status.kind == .needsPermissions {
                    Text("!")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(selected ? DictrTheme.accent : DictrTheme.accentText)
                        .frame(minWidth: 18, minHeight: 18)
                        .background(selected ? DictrTheme.accentText : DictrTheme.accent, in: Capsule())
                }
                if section == .updates, case .available = UpdateService.shared.status {
                    Text("1")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(selected ? DictrTheme.accent : DictrTheme.accentText)
                        .frame(minWidth: 18, minHeight: 18)
                        .background(selected ? DictrTheme.accentText : DictrTheme.accent, in: Capsule())
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 34)
            .background {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(selected ? DictrTheme.accent : (hovered == section.id ? DictrTheme.text.opacity(0.06) : .clear))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 ? section.id : (hovered == section.id ? nil : hovered) }
        .animation(.spring(response: 0.3, dampingFraction: 0.85), value: selected)
    }

    @ViewBuilder
    private var searchResults: some View {
        let results = SettingsSearchEntry.results(for: query)
        if results.isEmpty {
            Text("Ничего не найдено")
                .font(.dictrFootnote)
                .foregroundStyle(DictrTheme.secondary)
                .frame(maxWidth: .infinity)
                .padding(.top, 24)
        } else {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(results) { entry in
                    Button {
                        navigation.section = entry.section
                        query = ""
                    } label: {
                        HStack(spacing: 8) {
                            IconTile(symbol: entry.section.symbol, size: 22)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(entry.title)
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundStyle(DictrTheme.text)
                                    .lineLimit(1)
                                if entry.title != entry.section.title {
                                    Text(entry.section.title)
                                        .font(.system(size: 11))
                                        .foregroundStyle(DictrTheme.secondary)
                                }
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .frame(minHeight: 34)
                        .background {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(hovered == "result:\(entry.id)" ? DictrTheme.text.opacity(0.06) : .clear)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .onHover { hovered = $0 ? "result:\(entry.id)" : nil }
                }
            }
        }
    }

    private var statusCard: some View {
        Button {
            navigation.section = status.kind == .needsPermissions ? .dictation : .overview
        } label: {
            HStack(spacing: 8) {
                StatusDot(color: status.color, busy: status.busy)
                    .frame(width: 14, height: 14)
                VStack(alignment: .leading, spacing: 1) {
                    Text(status.title)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(DictrTheme.text)
                        .lineLimit(1)
                    Text(status.detail)
                        .font(.system(size: 11))
                        .foregroundStyle(DictrTheme.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.leading, 10)
            .padding(.trailing, 10)
            .frame(height: 52)
            .background(
                DictrTheme.text.opacity(hovered == "status" ? 0.10 : 0.06),
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 ? "status" : (hovered == "status" ? nil : hovered) }
    }
}
