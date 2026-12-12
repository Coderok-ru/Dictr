import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Foundation
import os

private let pasteLog = Logger(subsystem: "app.dictr", category: "paste")

/// Кэш кода ⌘V: TIS/HIToolbox требуют main queue — вызов с inserter-очереди даёт SIGTRAP.
final class CommandVKeyCache: @unchecked Sendable {
    static let shared = CommandVKeyCache()
    private let code = OSAllocatedUnfairLock<UInt16>(initialState: 9) // kVK_ANSI_V
    private var observer: NSObjectProtocol?

    var keyCode: UInt16 { code.withLock { $0 } }

    @MainActor
    func start() {
        rebuild()
        guard observer == nil else { return }
        let name = NSNotification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String)
        observer = DistributedNotificationCenter.default().addObserver(
            forName: name,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.rebuild() }
        }
    }

    @MainActor
    private func rebuild() {
        let resolved = Self.resolveOnMain()
        code.withLock { $0 = resolved }
    }

    @MainActor
    private static func resolveOnMain() -> UInt16 {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let rawLayout = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else {
            return 9
        }
        let data = Unmanaged<CFData>.fromOpaque(rawLayout).takeUnretainedValue() as Data
        let keyboardType = UInt32(LMGetKbdType())
        var deadKeyState: UInt32 = 0
        var chars = [UniChar](repeating: 0, count: 4)
        var length = 0

        for keyCode: UInt16 in 0..<128 {
            let status = data.withUnsafeBytes { raw -> OSStatus in
                guard let base = raw.baseAddress else { return -1 }
                let layout = base.assumingMemoryBound(to: UCKeyboardLayout.self)
                return UCKeyTranslate(
                    layout,
                    keyCode,
                    UInt16(kUCKeyActionDown),
                    0,
                    keyboardType,
                    OptionBits(kUCKeyTranslateNoDeadKeysMask),
                    &deadKeyState,
                    4,
                    &length,
                    &chars
                )
            }
            if status == noErr, length > 0 {
                let scalar = UnicodeScalar(chars[0])
                if scalar == "v" || scalar == "V" || scalar == "м" || scalar == "М" {
                    return keyCode
                }
            }
        }
        return 9
    }
}

/// Вставляет распознанный текст: сначала AX `kAXSelectedText`, иначе ⌘V с восстановлением буфера.
final class TextInserter: @unchecked Sendable {
    static let shared = TextInserter()

    private let queue = DispatchQueue(label: "app.dictr.inserter", qos: .userInitiated)

    struct PasteResult: Sendable {
        var inserted: Bool
        var viaAX: Bool
        var secure: Bool
    }

    func paste(_ text: String, completion: (@Sendable (PasteResult) -> Void)? = nil) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            completion?(PasteResult(inserted: false, viaAX: false, secure: false))
            return
        }
        queue.async { [self] in
            let result = performPaste(trimmed)
            completion?(result)
        }
    }

    func pasteSync(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        _ = performPaste(trimmed)
    }

    @discardableResult
    private func performPaste(_ text: String) -> PasteResult {
        guard AXIsProcessTrusted() else {
            copyOnly(text)
            return PasteResult(inserted: true, viaAX: false, secure: false)
        }
        if isSecureFieldFocused() {
            copyOnly(text)
            return PasteResult(inserted: false, viaAX: false, secure: true)
        }

        if insertViaAX(text) {
            pasteLog.notice("paste via AX (\(text.count) chars)")
            return PasteResult(inserted: true, viaAX: true, secure: false)
        }

        let pasteboard = NSPasteboard.general
        let snapshot = capturePasteboard(pasteboard)
        pasteboard.clearContents()
        guard pasteboard.setString(text, forType: .string) else {
            return PasteResult(inserted: false, viaAX: false, secure: false)
        }
        let insertedChangeCount = pasteboard.changeCount
        waitForOptionRelease()
        postCommandV()
        queue.asyncAfter(deadline: .now() + 0.35) { [self] in
            let current = NSPasteboard.general
            if current.changeCount == insertedChangeCount {
                restorePasteboard(snapshot, to: current)
            }
        }
        pasteLog.notice("paste via ⌘V (\(text.count) chars)")
        return PasteResult(inserted: true, viaAX: false, secure: false)
    }

    private func insertViaAX(_ text: String) -> Bool {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.2)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID()
        else { return false }
        let element = unsafeDowncast(value, to: AXUIElement.self)
        if attribute(element, kAXSubroleAttribute) == "AXSecureTextField" { return false }
        guard let role = attribute(element, kAXRoleAttribute),
              [kAXTextAreaRole as String, kAXTextFieldRole as String, kAXComboBoxRole as String].contains(role)
        else { return false }
        if insideWeb(element) { return false }
        var settable: DarwinBoolean = false
        guard AXUIElementIsAttributeSettable(element, kAXSelectedTextAttribute as CFString, &settable) == .success,
              settable.boolValue
        else { return false }
        return AXUIElementSetAttributeValue(element, kAXSelectedTextAttribute as CFString, text as CFString) == .success
    }

    private func copyOnly(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private func waitForOptionRelease() {
        let deadline = CFAbsoluteTimeGetCurrent() + 0.18
        while CFAbsoluteTimeGetCurrent() < deadline {
            let flags = CGEventSource.flagsState(.combinedSessionState)
            if !flags.contains(.maskAlternate) { return }
            Thread.sleep(forTimeInterval: 0.01)
        }
    }

    private func postCommandV() {
        let vCode = CommandVKeyCache.shared.keyCode
        let source = CGEventSource(stateID: .combinedSessionState)
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: vCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: vCode, keyDown: false) else { return }
        down.flags = .maskCommand
        up.flags = []
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
    }

    private func isSecureFieldFocused() -> Bool {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.2)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return false }
        let element = unsafeDowncast(value, to: AXUIElement.self)
        return attribute(element, kAXSubroleAttribute) == "AXSecureTextField"
    }

    private func attribute(_ element: AXUIElement, _ name: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value as? String
    }

    private func insideWeb(_ element: AXUIElement) -> Bool {
        var current: AXUIElement? = element
        for _ in 0..<40 {
            guard let node = current else { return false }
            if attribute(node, kAXRoleAttribute) == "AXWebArea" { return true }
            var parent: CFTypeRef?
            guard AXUIElementCopyAttributeValue(node, kAXParentAttribute as CFString, &parent) == .success,
                  let parent, CFGetTypeID(parent) == AXUIElementGetTypeID()
            else { return false }
            current = unsafeDowncast(parent, to: AXUIElement.self)
        }
        return false
    }

    private struct PasteboardSnapshot {
        var items: [[NSPasteboard.PasteboardType: Data]]
    }

    private func capturePasteboard(_ pasteboard: NSPasteboard) -> PasteboardSnapshot {
        var items: [[NSPasteboard.PasteboardType: Data]] = []
        for item in pasteboard.pasteboardItems ?? [] {
            var entry: [NSPasteboard.PasteboardType: Data] = [:]
            for type in item.types {
                if let data = item.data(forType: type) {
                    entry[type] = data
                }
            }
            if !entry.isEmpty { items.append(entry) }
        }
        return PasteboardSnapshot(items: items)
    }

    private func restorePasteboard(_ snapshot: PasteboardSnapshot, to pasteboard: NSPasteboard) {
        let objects: [NSPasteboardItem] = snapshot.items.map { entry in
            let item = NSPasteboardItem()
            for (type, data) in entry {
                item.setData(data, forType: type)
            }
            return item
        }
        pasteboard.clearContents()
        if !objects.isEmpty {
            pasteboard.writeObjects(objects)
        }
    }
}
