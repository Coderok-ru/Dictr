import AppKit
import SwiftUI

/// Итоговое состояние Dictr для строки меню, панели и боковой колонки настроек.
struct DictrStatus: Equatable {
    enum Kind: Equatable {
        case ready
        case recording
        case loading
        case needsPermissions
        case listenerFailed
    }

    let kind: Kind
    let title: String
    let detail: String

    var color: Color {
        switch kind {
        case .ready: return DictrTheme.text
        case .loading: return DictrTheme.gray
        case .recording, .needsPermissions, .listenerFailed: return DictrTheme.red
        }
    }

    var busy: Bool { kind == .loading || kind == .recording }
    var needsAttention: Bool { kind == .needsPermissions || kind == .listenerFailed }

    @MainActor
    static func make(model: AppModel, permissions: Permissions, settings: SettingsStore) -> DictrStatus {
        let detail = "\(settings.modelChoice.shortTitle) · \(settings.languageTitle)"
        if model.isRecording {
            return DictrStatus(kind: .recording, title: "Слушаю…", detail: detail)
        }
        if !permissions.snapshot.isReady(for: settings.modelChoice) || model.shortcutState == .needsAccessibility {
            return DictrStatus(kind: .needsPermissions, title: "Нужны разрешения", detail: "Откройте Dictr, чтобы их выдать")
        }
        if model.shortcutState == .failed {
            return DictrStatus(kind: .listenerFailed, title: "Сочетание не запустилось", detail: "Dictr пробует снова каждую секунду")
        }
        if !model.isModelReady {
            let title = model.modelPhase ?? "Готовлю модель…"
            let progressDetail: String
            if let p = model.modelDownloadProgress {
                progressDetail = String(format: "%.0f%% · %@", p * 100, detail)
            } else {
                progressDetail = detail
            }
            return DictrStatus(kind: .loading, title: title, detail: progressDetail)
        }
        switch model.cleanupStatus {
        case .running:
            return DictrStatus(kind: .loading, title: "ИИ правит текст…", detail: detail)
        case .revised(let seconds):
            return DictrStatus(
                kind: .ready,
                title: "ИИ исправил текст",
                detail: String(format: "%.1f с · %@", seconds, detail)
            )
        case .unchanged(let seconds):
            return DictrStatus(
                kind: .ready,
                title: "ИИ: правок не нужно",
                detail: String(format: "%.1f с · текст уже нормальный", seconds)
            )
        case .skipped(let reason):
            return DictrStatus(kind: .ready, title: "ИИ пропустил", detail: reason)
        case .failed(let reason):
            return DictrStatus(kind: .ready, title: "ИИ не смог поправить", detail: reason)
        case .idle:
            break
        }
        return DictrStatus(kind: .ready, title: "Готов — зажмите ⌥", detail: model.lastError ?? detail)
    }
}

/// Значок Dictr в строке меню и выпадающая панель под ним.
@MainActor
final class StatusBarController: NSObject {
    static let shared = StatusBarController()

    private var item: NSStatusItem?
    private let motion = StatusIconMotion()
    private let panel = StatusPanelController()
    private var lastLook: (recording: Bool, dimmed: Bool, badge: Bool, working: Bool, title: String)?

    func install() {
        guard item == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.autosaveName = "Dictr"
        item.button?.target = self
        item.button?.action = #selector(pressed(_:))
        item.button?.sendAction(on: [.leftMouseDown, .rightMouseDown])
        self.item = item
        refresh()
    }

    func refresh() {
        guard let button = item?.button else { return }
        let model = AppModel.shared
        let status = DictrStatus.make(model: model, permissions: .shared, settings: .shared)
        let moves = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let recording = model.isRecording
        let dimmed = status.kind == .needsPermissions
        let badge = status.needsAttention
        let working = status.kind == .loading
        let look = (recording, dimmed, badge, working, status.title)
        if let lastLook, lastLook == look { return }
        lastLook = look

        if recording {
            if moves {
                button.image = StatusIconMotion.empty()
            } else {
                let image = NSImage(systemSymbolName: "mic.fill", accessibilityDescription: nil)
                image?.isTemplate = true
                button.image = image
            }
        } else {
            button.image = AppGlyph.image(dimmed: dimmed, badge: badge)
        }
        motion.set(!moves ? .still : recording ? .recording : working ? .working : .still, button)
        button.toolTip = "Dictr — \(status.title)"
        button.setAccessibilityLabel(button.toolTip)
    }

    @objc private func pressed(_ sender: Any?) {
        if panel.isOpen {
            panel.close()
            return
        }
        guard let button = item?.button, let window = button.window else { return }
        button.highlight(true)
        panel.open(under: window.frame, closed: { [weak button] in
            button?.highlight(false)
        })
    }

    func closePanel() {
        panel.close()
    }
}

private final class StatusPanelWindow: NSPanel {
    var anchorTop: CGFloat?
    var onKey: ((NSEvent) -> Bool)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func setFrame(_ frameRect: NSRect, display flag: Bool) {
        var frame = frameRect
        if let anchorTop {
            frame.origin.y = anchorTop - frame.height
        }
        super.setFrame(frame, display: flag)
    }

    override func keyDown(with event: NSEvent) {
        if onKey?(event) != true {
            super.keyDown(with: event)
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if onKey?(event) == true { return true }
        return super.performKeyEquivalent(with: event)
    }
}

@MainActor
private final class StatusPanelController: NSObject, NSWindowDelegate {
    static let width: CGFloat = 320

    private var window: StatusPanelWindow?
    private var monitors: [Any] = []
    private var closed: (() -> Void)?

    var isOpen: Bool { window != nil }

    func open(under anchor: NSRect, closed: @escaping () -> Void) {
        close()
        self.closed = closed

        let content = StatusPanelView(close: { [weak self] in self?.close() })
            .environmentObject(AppModel.shared)
            .environmentObject(Permissions.shared)
            .environmentObject(SettingsStore.shared)
        let hosting = NSHostingController(rootView: content)
        hosting.sizingOptions = [.preferredContentSize]
        let size = hosting.view.fittingSize

        let screen = NSScreen.screens.first { $0.frame.intersects(anchor) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? anchor
        let top = min(anchor.minY, visible.maxY) - 6
        let left = min(max(anchor.midX - Self.width / 2, visible.minX + 8), visible.maxX - Self.width - 8)

        let panel = StatusPanelWindow(
            contentRect: NSRect(x: round(left), y: round(top - size.height), width: Self.width, height: size.height),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.anchorTop = round(top)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isFloatingPanel = true
        panel.level = .popUpMenu
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.collectionBehavior = [.transient, .ignoresCycle, .fullScreenAuxiliary, .moveToActiveSpace]
        panel.delegate = self
        panel.contentViewController = hosting
        panel.contentView?.wantsLayer = true
        panel.contentView?.layer?.cornerRadius = 14
        panel.contentView?.layer?.cornerCurve = .continuous
        panel.contentView?.layer?.masksToBounds = true
        panel.onKey = { [weak self] event in self?.key(event) ?? false }
        panel.setAccessibilityLabel("Dictr")
        window = panel

        let moves = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        panel.alphaValue = moves ? 0 : 1
        panel.makeKeyAndOrderFront(nil)
        panel.invalidateShadow()
        if moves {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.12
                panel.animator().alphaValue = 1
            }
        }

        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown], handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }) {
            monitors.append(monitor)
        }
    }

    func windowDidResignKey(_ notification: Notification) {
        guard let window, notification.object as? NSWindow === window else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.window === window, !window.isKeyWindow else { return }
            self.close()
        }
    }

    private func key(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if flags == .command, let typed = event.charactersIgnoringModifiers?.lowercased() {
            if typed == "q" {
                close()
                NSApp.terminate(nil)
                return true
            }
            if typed == "w" || typed == "," {
                close()
                if typed == "," { SettingsWindowController.shared.show(.overview) }
                return true
            }
        }
        if event.keyCode == 53 {
            close()
            return true
        }
        return false
    }

    func close() {
        guard let window else { return }
        self.window = nil
        monitors.forEach { NSEvent.removeMonitor($0) }
        monitors = []
        window.delegate = nil
        window.onKey = nil
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            window.ignoresMouseEvents = true
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = 0.1
                window.animator().alphaValue = 0
            }, completionHandler: {
                MainActor.assumeIsolated { window.orderOut(nil) }
            })
        } else {
            window.orderOut(nil)
        }
        let closed = self.closed
        self.closed = nil
        closed?()
    }
}

/// Содержимое панели по мотивам `status_panel.loom` из Dictator.
struct StatusPanelView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var permissions: Permissions
    @EnvironmentObject private var settings: SettingsStore
    @ObservedObject private var history = HistoryStore.shared
    @ObservedObject private var latency = LatencyStore.shared
    @ObservedObject private var updater = UpdateService.shared
    let close: () -> Void

    @State private var hovered: String?

    private var status: DictrStatus {
        DictrStatus.make(model: model, permissions: permissions, settings: settings)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            stats
                .padding(.horizontal, 12)
                .padding(.bottom, 10)
            if let sample = latency.latest {
                Text(sample.summary)
                    .font(.system(size: 11))
                    .foregroundStyle(DictrTheme.secondary)
                    .lineLimit(2)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 8)
            }
            VStack(spacing: 8) {
                commandGroup(primaryCommands)
                if history.latest != nil {
                    commandGroup(historyCommands)
                }
                commandGroup([
                    PanelCommand(id: "quit", symbol: "power", title: "Выйти из Dictr", shortcut: "⌘Q") {
                        NSApp.terminate(nil)
                    }
                ])
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 12)
        }
        .frame(width: StatusPanelController.width)
        .background(DictrTheme.groupedBackground)
        .onReceive(Timer.publish(every: 1.5, on: .main, in: .common).autoconnect()) { _ in
            permissions.refresh()
        }
    }

    private var header: some View {
        HStack(spacing: 0) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .interpolation(.high)
                .frame(width: 56, height: 56)
                .frame(width: 68, height: 68)
                .padding(2)

            VStack(alignment: .leading, spacing: 2) {
                Text("Dictr")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(DictrTheme.text)
                HStack(spacing: 5) {
                    StatusDot(color: status.color, busy: status.busy)
                    Text(status.title)
                        .font(.system(size: 12.5))
                        .foregroundStyle(DictrTheme.text)
                        .lineLimit(1)
                }
                Text(status.detail)
                    .font(.system(size: 11.5))
                    .foregroundStyle(DictrTheme.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .padding(.leading, 2)
            .padding(.trailing, 14)
            Spacer(minLength: 0)
        }
        .frame(height: 72)
    }

    private var stats: some View {
        HStack(spacing: 8) {
            statCard(id: "model", value: settings.modelChoice.shortTitle, caption: "Модель", section: .dictation)
            statCard(id: "language", value: settings.languageShortTitle, caption: "Язык", section: .dictation)
            statCard(
                id: "permissions",
                value: "\(permissions.snapshot.grantedCount(for: settings.modelChoice))/\(permissions.snapshot.requiredCount(for: settings.modelChoice))",
                caption: "Разрешения",
                section: .dictation
            )
        }
    }

    private func statCard(id: String, value: String, caption: String, section: SettingsSection) -> some View {
        Button {
            close()
            SettingsWindowController.shared.show(section)
        } label: {
            VStack(spacing: 2) {
                Text(value)
                    .font(.system(size: 15, weight: .semibold).monospacedDigit())
                    .foregroundStyle(DictrTheme.text)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Text(caption)
                    .font(.system(size: 11))
                    .foregroundStyle(DictrTheme.secondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 4)
            .frame(maxWidth: .infinity, minHeight: 54)
            .background {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(DictrTheme.card)
                    .overlay {
                        if hovered == "stat-\(id)" {
                            RoundedRectangle(cornerRadius: 12, style: .continuous).fill(DictrTheme.text.opacity(0.08))
                        }
                    }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 ? "stat-\(id)" : (hovered == "stat-\(id)" ? nil : hovered) }
    }

    private var historyCommands: [PanelCommand] {
        guard let latest = history.latest else { return [] }
        var commands = [
            PanelCommand(id: "copy-last", symbol: "doc.on.clipboard", title: "Скопировать последнее") { [close] in
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(latest.text, forType: .string)
                close()
            },
            PanelCommand(id: "paste-last", symbol: "text.insert", title: "Вставить последнее") { [close] in
                close()
                TextInserter.shared.paste(latest.text)
            },
        ]
        if settings.cleanupEnabled {
            commands.append(
                PanelCommand(id: "reclean", symbol: "wand.and.stars", title: "Исправить ещё раз") { [close, model] in
                    close()
                    model.recleanLatest()
                }
            )
        }
        return commands
    }

    private var primaryCommands: [PanelCommand] {
        var commands: [PanelCommand] = []
        switch status.kind {
        case .needsPermissions:
            commands.append(PanelCommand(id: "attention", symbol: "exclamationmark.triangle.fill", title: "Выдать разрешения") { [close] in
                close()
                SettingsWindowController.shared.show(.dictation)
            })
        case .listenerFailed:
            commands.append(PanelCommand(id: "attention", symbol: "exclamationmark.triangle.fill", title: "Сочетание ⌥ не запустилось") { [close] in
                close()
                SettingsWindowController.shared.show(.dictation)
            })
        default:
            break
        }
        if case .available(let info) = updater.status {
            commands.append(PanelCommand(id: "update", symbol: "arrow.down.circle.fill", title: "Обновить до \(info.version)") { [close] in
                close()
                SettingsWindowController.shared.show(.updates)
            })
        }
        commands.append(PanelCommand(id: "open", symbol: "macwindow", title: "Открыть Dictr", shortcut: "⌘,") { [close] in
            close()
            SettingsWindowController.shared.show(.overview)
        })
        commands.append(PanelCommand(id: "about", symbol: "info.circle", title: "О программе") { [close] in
            close()
            SettingsWindowController.shared.show(.about)
        })
        return commands
    }

    private func commandGroup(_ commands: [PanelCommand]) -> some View {
        VStack(spacing: 0) {
            ForEach(commands) { command in
                Button {
                    command.run()
                } label: {
                    HStack(spacing: 10) {
                        IconTile(symbol: command.symbol)
                        Text(command.title)
                            .font(.system(size: 13))
                            .foregroundStyle(DictrTheme.text)
                            .lineLimit(1)
                        Spacer(minLength: 8)
                        if let shortcut = command.shortcut {
                            Text(shortcut)
                                .font(.system(size: 12))
                                .foregroundStyle(DictrTheme.secondary)
                        }
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 36)
                    .background {
                        if hovered == command.id {
                            RoundedRectangle(cornerRadius: 9, style: .continuous).fill(DictrTheme.text.opacity(0.08))
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { hovered = $0 ? command.id : (hovered == command.id ? nil : hovered) }
            }
        }
        .padding(4)
        .background(DictrTheme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

private struct PanelCommand: Identifiable {
    let id: String
    let symbol: String
    let title: String
    var shortcut: String?
    let run: () -> Void
}
