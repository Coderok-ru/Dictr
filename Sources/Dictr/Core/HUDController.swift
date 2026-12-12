import AppKit
import os
import QuartzCore

final class DictrHUDPanel: NSPanel {
    init() {
        super.init(
            contentRect: NSRect(origin: .zero, size: HUDContent.window),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        becomesKeyOnlyIfNeeded = true
        isExcludedFromWindowsMenu = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        ignoresMouseEvents = true
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .canJoinAllApplications, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        level = .statusBar
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}

/// Волна DotScope у курсора (порт Dictator MIT без live-pill и перелёта слов).
@MainActor
final class HUDController: NSObject {
    static let shared = HUDController()
    static let followInterval = 0.016

    nonisolated static let meter = DictationMeter()

    var bottom = false
    var meterSource: DictationMeter? = HUDController.meter

    private var model: DictationIndicatorModel
    private var panel: DictrHUDPanel?
    private var scope: DotScopeMetalView?
    private var placed: HUDPlaced?
    private var layout = HUDLayout()
    private var shown = false
    private var dark = false
    private var reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    private var followed = 0.0
    private var announced: String?

    private override init() {
        model = DictationIndicatorModel(tuning: DotScopeTuning(), now: CACurrentMediaTime())
        super.init()
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(displayOptionsChanged(_:)),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil
        )
    }

    func prepare() {
        guard panel == nil else { return }
        let panel = DictrHUDPanel()
        let scope = DotScopeMetalView(frame: NSRect(origin: .zero, size: HUDContent.window))
        scope.autoresizingMask = [.width, .height]
        scope.step = { [unowned self] now, dt in
            self.frame(now: now, dt: dt)
        }
        scope.idle = { [unowned self] in
            self.hide()
        }
        panel.contentView = scope
        self.panel = panel
        self.scope = scope
        DispatchQueue.global(qos: .userInitiated).async {
            let compiled = DotScopeRendererBox.compile()
            Task { @MainActor in
                self.scope?.install(compiled.renderer)
            }
        }
    }

    func handle(_ event: DictationIndicatorEvent) {
        prepare()
        switch event {
        case .started, .configure:
            placed = nil
            dark = Self.systemDark()
        default:
            break
        }
        model.handle(event, now: CACurrentMediaTime(), reduceMotion: reduceMotion)
        announce(after: event)
        if Self.shows(event) || (shown && !Self.isMeter(event)) {
            show()
        }
    }

    func started() { handle(.started) }
    func submitted(job: UInt64) { handle(.submitted(job: job)) }
    func failed(job: UInt64) { handle(.jobFailed(job: job)) }
    func cancelled() { handle(.cancelled) }

    func completed(job: UInt64, copied: Bool = false, message: String? = nil) {
        handle(.jobCompleted(job: job))
        announce(message ?? (copied ? "Скопировано" : "Вставлено"))
    }

    private func announce(_ text: String) {
        announced = text
        NSAccessibility.post(
            element: NSApplication.shared,
            notification: .announcementRequested,
            userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue]
        )
    }

    private func announce(after event: DictationIndicatorEvent) {
        let text: String
        switch event {
        case .started:
            announced = nil
            text = "Диктовка"
        case .submitted, .transcribing, .processing:
            text = "Распознавание"
        case .failed, .jobFailed:
            text = "Диктовка не удалась"
        case .reset, .discarded, .cancelled:
            announced = nil
            return
        default:
            return
        }
        if announced != text {
            announce(text)
        }
    }

    private func show() {
        guard let panel, let scope else { return }
        if !shown {
            dark = Self.systemDark()
        }
        place()
        if !shown {
            shown = true
            panel.orderFrontRegardless()
        }
        scope.start()
    }

    private func hide() {
        shown = false
        placed = nil
        scope?.pause()
        panel?.orderOut(nil)
    }

    private func place() {
        guard let panel, let screen = Self.pointerScreen() else { return }
        let tuning = model.tuning
        var metrics = Self.metrics(screen)
        if tuning.pretendNotch {
            metrics = metrics.pretendingNotch
        }
        let next = HUDPlacement.place(
            tuning.placement,
            screen: metrics,
            content: HUDPlacement.content(islandSpread: Double(tuning.islandSpread)),
            bottom: bottom
        )
        guard next != placed else { return }
        placed = next
        layout = next.layout
        model.setIsland(next.layout.island)
        panel.level = NSWindow.Level(rawValue: next.windowLevel)
        panel.setFrameTopLeftPoint(next.topLeft)
    }

    private func frame(now: Double, dt: Double) -> DotScopeDraw? {
        if now - followed >= Self.followInterval {
            followed = now
            place()
        }
        guard model.active else { return nil }
        if let meterSource {
            let reading = meterSource.reading(now: DictationClock.now())
            model.handle(
                .meter(average: reading?.rms ?? 0, peak: reading?.peak ?? 0),
                now: now,
                reduceMotion: reduceMotion
            )
        }
        let frame = model.step(now: now, dt: dt, reduceMotion: reduceMotion)
        guard model.active else { return nil }
        return DotScopeDraw(frame: frame, layout: layout, dark: dark)
    }

    @objc private func displayOptionsChanged(_ notification: Notification) {
        reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    static func shows(_ event: DictationIndicatorEvent) -> Bool {
        switch event {
        case .started, .submitted, .transcribing, .processing, .failed:
            return true
        default:
            return false
        }
    }

    static func isMeter(_ event: DictationIndicatorEvent) -> Bool {
        if case .meter = event { return true }
        return false
    }

    static func systemDark() -> Bool {
        NSApplication.shared.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    static func pointerScreen() -> NSScreen? {
        let screens = NSScreen.screens
        let main = NSScreen.main.flatMap { screens.firstIndex(of: $0) }
        guard let index = HUDPlacement.screenIndex(
            containing: NSEvent.mouseLocation,
            in: screens.map(\.frame),
            main: main
        ) else {
            return NSScreen.main
        }
        return screens[index]
    }

    static func metrics(_ screen: NSScreen) -> HUDScreen {
        HUDScreen(
            frame: screen.frame,
            visible: screen.visibleFrame,
            safeAreaTop: Double(screen.safeAreaInsets.top),
            auxiliaryTopLeft: screen.auxiliaryTopLeftArea,
            auxiliaryTopRight: screen.auxiliaryTopRightArea,
            statusBarThickness: Double(NSStatusBar.system.thickness),
            backingScale: Double(screen.backingScaleFactor)
        )
    }
}
