import ApplicationServices
import CoreGraphics
import Foundation
import os

/// Состояние глобального слушателя клавиш.
enum ShortcutListenerState: Equatable, Sendable {
    /// Слушатель ещё не запускался.
    case idle
    /// Перехватчики клавиш созданы и работают.
    case listening
    /// Нет разрешения Универсального доступа (или macOS считает старое разрешение недействительным).
    case needsAccessibility
    /// Разрешение есть, но macOS не дала создать перехватчик клавиш.
    case failed
}

/// Глобальный слушатель клавиши Option (⌥).
///
/// Алгоритм жеста воспроизводит поведение TelegramMessenger/Dictator (MIT):
/// - `flagsChanged` слушается в режиме `listenOnly`, поэтому системные сочетания с ⌥ не блокируются;
/// - если при зажатом ⌥ нажата другая клавиша, жест считается сочетанием и диктовка отменяется;
/// - удержание ⌥ записывает речь, отпускание завершает и вставляет текст;
/// - быстрый двойной тап ⌥ фиксирует запись (свободные руки), следующий тап завершает её;
/// - Esc во время записи отменяет диктовку без вставки.
///
/// Перехватчики живут на отдельном потоке со своим run loop. Раз в секунду монитор проверяет
/// `AXIsProcessTrusted()` и состояние перехватчиков: если доступ выдали после запуска, он слетел
/// после пересборки или система отключила перехватчик, слушатель пересоздаётся без перезапуска приложения.
final class ShortcutMonitor: @unchecked Sendable {
    var onStart: (() -> Void)?
    var onFinish: (() -> Void)?
    var onCancel: (() -> Void)?
    /// Вызывается на потоке слушателя при каждой смене состояния.
    var onStateChange: ((ShortcutListenerState) -> Void)?

    private static let healthInterval: CFTimeInterval = 1.0

    private let queue = DispatchQueue(label: "app.dictr.shortcut", qos: .userInteractive)
    private let logger = Logger(subsystem: "app.dictr", category: "shortcut")

    // Доступны только с потока слушателя.
    private var flagsPort: CFMachPort?
    private var flagsSource: CFRunLoopSource?
    private var keyPort: CFMachPort?
    private var keySource: CFRunLoopSource?
    private var healthTimer: CFRunLoopTimer?
    private var state: ShortcutListenerState = .idle

    private let control = NSLock()
    private var thread: Thread?
    private var runLoop: CFRunLoop?

    private let lock = NSLock()
    private var optionHeld = false
    private var usedChord = false
    private var recording = false
    private var locked = false
    private var pressStartedAt: CFAbsoluteTime = 0
    private var pendingStop: DispatchWorkItem?
    private var doubleTapWindow: TimeInterval = 0.28
    private var holdThreshold: TimeInterval = 0.22

    func start() {
        control.lock()
        defer { control.unlock() }
        guard thread == nil else { return }
        let thread = Thread { [weak self] in
            self?.run()
        }
        thread.name = "app.dictr.shortcut-taps"
        thread.qualityOfService = .userInteractive
        self.thread = thread
        thread.start()
    }

    func stop() {
        control.lock()
        let running = runLoop
        thread = nil
        control.unlock()
        guard let running else { return }
        CFRunLoopPerformBlock(running, CFRunLoopMode.commonModes.rawValue) {
            CFRunLoopStop(CFRunLoopGetCurrent())
        }
        CFRunLoopWakeUp(running)
    }

    func setRecording(_ active: Bool) {
        lock.withLock {
            recording = active
            if !active {
                locked = false
                pendingStop?.cancel()
                pendingStop = nil
            }
        }
    }

    func cancelFromUI() {
        queue.async { [weak self] in
            self?.resetState(notify: true)
        }
    }

    // MARK: - Поток слушателя

    private func run() {
        let current = CFRunLoopGetCurrent()
        control.withLock { runLoop = current }

        checkHealth()
        let timer = CFRunLoopTimerCreateWithHandler(
            nil,
            CFAbsoluteTimeGetCurrent() + Self.healthInterval,
            Self.healthInterval,
            0,
            0
        ) { [weak self] _ in
            autoreleasepool { self?.checkHealth() }
        }
        CFRunLoopTimerSetTolerance(timer, Self.healthInterval / 5)
        CFRunLoopAddTimer(current, timer, .commonModes)
        healthTimer = timer

        CFRunLoopRun()

        if let healthTimer {
            CFRunLoopTimerInvalidate(healthTimer)
        }
        healthTimer = nil
        detachAll()
        control.withLock { runLoop = nil }
        setState(.idle)
    }

    /// Пересоздаёт перехватчики, если доступ выдан, а они отсутствуют, невалидны или отключены системой.
    private func checkHealth() {
        guard AXIsProcessTrusted() else {
            if flagsPort != nil || keyPort != nil {
                logger.notice("Accessibility is not trusted; detaching shortcut taps")
                detachAll()
                resetState(notify: true)
            }
            setState(.needsAccessibility)
            return
        }

        let flagsOK = ensure(kind: .flags)
        let keyOK = ensure(kind: .key)
        if flagsOK && keyOK {
            setState(.listening)
        } else {
            setState(.failed)
        }
    }

    private enum TapKind {
        case flags
        case key
    }

    private func ensure(kind: TapKind) -> Bool {
        let port = kind == .flags ? flagsPort : keyPort
        if let port {
            if !CFMachPortIsValid(port) {
                detach(kind)
            } else if !CGEvent.tapIsEnabled(tap: port) {
                CGEvent.tapEnable(tap: port, enable: true)
                if CGEvent.tapIsEnabled(tap: port) { return true }
                detach(kind)
            } else {
                return true
            }
        }
        let attached = attach(kind)
        if attached {
            logger.notice("shortcut tap attached: \(kind == .flags ? "flags" : "key", privacy: .public)")
        }
        return attached
    }

    private func attach(_ kind: TapKind) -> Bool {
        guard let runLoop = control.withLock({ runLoop }) else { return false }
        let context = Unmanaged.passUnretained(self).toOpaque()

        let port: CFMachPort?
        switch kind {
        case .flags:
            port = CGEvent.tapCreate(
                tap: .cgAnnotatedSessionEventTap,
                place: .headInsertEventTap,
                options: .listenOnly,
                eventsOfInterest: CGEventMask(1 << CGEventType.flagsChanged.rawValue),
                callback: { _, type, event, refcon in
                    guard let refcon else { return Unmanaged.passUnretained(event) }
                    let monitor = Unmanaged<ShortcutMonitor>.fromOpaque(refcon).takeUnretainedValue()
                    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                        monitor.reenable(.flags)
                        return Unmanaged.passUnretained(event)
                    }
                    monitor.handleFlags(event)
                    return Unmanaged.passUnretained(event)
                },
                userInfo: context
            )
        case .key:
            port = CGEvent.tapCreate(
                tap: .cgAnnotatedSessionEventTap,
                place: .headInsertEventTap,
                options: .defaultTap,
                eventsOfInterest: CGEventMask((1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue)),
                callback: { _, type, event, refcon in
                    guard let refcon else { return Unmanaged.passUnretained(event) }
                    let monitor = Unmanaged<ShortcutMonitor>.fromOpaque(refcon).takeUnretainedValue()
                    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                        monitor.reenable(.key)
                        return Unmanaged.passUnretained(event)
                    }
                    return monitor.handleKey(event) ? nil : Unmanaged.passUnretained(event)
                },
                userInfo: context
            )
        }

        guard let port, let source = CFMachPortCreateRunLoopSource(nil, port, 0) else {
            return false
        }
        CFRunLoopAddSource(runLoop, source, .commonModes)
        switch kind {
        case .flags:
            flagsPort = port
            flagsSource = source
        case .key:
            keyPort = port
            keySource = source
        }
        return true
    }

    private func reenable(_ kind: TapKind) {
        if let port = kind == .flags ? flagsPort : keyPort {
            CGEvent.tapEnable(tap: port, enable: true)
        }
    }

    private func detach(_ kind: TapKind) {
        let port = kind == .flags ? flagsPort : keyPort
        let source = kind == .flags ? flagsSource : keySource
        if let port {
            CGEvent.tapEnable(tap: port, enable: false)
            CFMachPortInvalidate(port)
        }
        if let source, let runLoop = control.withLock({ runLoop }) {
            CFRunLoopRemoveSource(runLoop, source, .commonModes)
        }
        switch kind {
        case .flags:
            flagsPort = nil
            flagsSource = nil
        case .key:
            keyPort = nil
            keySource = nil
        }
    }

    private func detachAll() {
        detach(.flags)
        detach(.key)
    }

    private func setState(_ next: ShortcutListenerState) {
        guard next != state else { return }
        state = next
        logger.notice("shortcut listener state: \(String(describing: next), privacy: .public)")
        onStateChange?(next)
    }

    // MARK: - Жест

    private func handleFlags(_ event: CGEvent) {
        let code = UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
        guard code == 58 || code == 61 else { return } // kVK_Option / kVK_RightOption
        let isDown = event.flags.contains(.maskAlternate)

        let action: (() -> Void)? = lock.withLock {
            if isDown && !optionHeld {
                optionHeld = true
                usedChord = false
                pressStartedAt = CFAbsoluteTimeGetCurrent()
                pendingStop?.cancel()
                pendingStop = nil
                if locked {
                    locked = false
                    recording = false
                    return { [weak self] in self?.onFinish?() }
                }
                recording = true
                return { [weak self] in self?.onStart?() }
            } else if !isDown && optionHeld {
                optionHeld = false
                guard recording, !usedChord else { return nil }
                let held = CFAbsoluteTimeGetCurrent() - pressStartedAt
                if held < holdThreshold {
                    // Возможно, это первый тап двойного нажатия: даём короткое окно на второй тап.
                    let work = DispatchWorkItem { [weak self] in
                        guard let self else { return }
                        let shouldStop = self.lock.withLock { () -> Bool in
                            guard self.recording, !self.locked else { return false }
                            self.recording = false
                            return true
                        }
                        if shouldStop { self.onFinish?() }
                    }
                    pendingStop = work
                    queue.asyncAfter(deadline: .now() + doubleTapWindow, execute: work)
                    return nil
                } else {
                    recording = false
                    return { [weak self] in self?.onFinish?() }
                }
            }
            return nil
        }
        action?()
    }

    /// Возвращает true, если событие нужно проглотить (только Esc при активной записи).
    private func handleKey(_ event: CGEvent) -> Bool {
        guard event.type == .keyDown else { return false }
        let code = UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))

        let action: (() -> Void)? = lock.withLock {
            if code == 53 && recording { // Esc
                recording = false
                locked = false
                usedChord = true
                pendingStop?.cancel()
                pendingStop = nil
                return { [weak self] in self?.onCancel?() }
            }
            if optionHeld {
                usedChord = true
                if recording && CFAbsoluteTimeGetCurrent() - pressStartedAt < 0.4 {
                    recording = false
                    pendingStop?.cancel()
                    pendingStop = nil
                    return { [weak self] in self?.onCancel?() }
                }
            }
            return nil
        }
        action?()
        return false
    }

    private func resetState(notify: Bool) {
        let shouldCancel = lock.withLock { () -> Bool in
            let wasActive = recording
            recording = false
            locked = false
            optionHeld = false
            usedChord = true
            pendingStop?.cancel()
            pendingStop = nil
            return wasActive
        }
        if shouldCancel && notify {
            onCancel?()
        }
    }
}
