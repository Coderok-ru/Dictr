import ApplicationServices
import Foundation
import os

private let replacerLog = Logger(subsystem: "app.dictr", category: "cleanup")

/// Якорь вставленного текста для последующей AI-замены.
struct CleanupAnchor: @unchecked Sendable {
    let element: AXUIElement
    let location: Int
    let length: Int
    let original: String
}

enum CleanupReplacer {
    static let timeout: Float = 0.25
    private static let roles: Set<String> = [
        kAXTextAreaRole as String,
        kAXTextFieldRole as String,
        kAXComboBoxRole as String,
    ]

    /// Снимок focused-поля до вставки (location = caret, length = 0).
    static func capturePreInsert() -> CleanupAnchor? {
        guard let field = focusedEditable() else { return nil }
        guard let selection = selection(of: field), selection.length == 0 else { return nil }
        return CleanupAnchor(element: field, location: selection.location, length: 0, original: "")
    }

    /// После вставки: длина = utf16 count вставленного текста.
    static func finalize(_ pre: CleanupAnchor?, inserted: String) -> CleanupAnchor? {
        guard let pre else { return nil }
        let length = inserted.utf16.count
        guard length > 0 else { return nil }
        return CleanupAnchor(element: pre.element, location: pre.location, length: length, original: inserted)
    }

    static func replace(_ anchor: CleanupAnchor, with cleaned: String) -> Bool {
        guard cleaned != anchor.original else { return true }
        AXUIElementSetMessagingTimeout(anchor.element, timeout)
        let range = CFRange(location: anchor.location, length: anchor.length)
        guard let current = text(of: anchor.element, range: range), current == anchor.original else {
            replacerLog.notice("cleanup replace skipped: field content changed")
            return false
        }
        guard select(anchor.element, range: range) else {
            replacerLog.notice("cleanup replace skipped: selection refused")
            return false
        }
        let status = AXUIElementSetAttributeValue(
            anchor.element,
            kAXSelectedTextAttribute as CFString,
            cleaned as CFString
        )
        if status == .success {
            return true
        }
        replacerLog.notice("cleanup replace via AX failed (\(status.rawValue)), trying ⌘V")
        return pasteFallback(cleaned)
    }

    private static func pasteFallback(_ text: String) -> Bool {
        TextInserter.shared.pasteSync(text)
        return true
    }

    static func focusedIsSecure() -> Bool {
        guard let element = focusedElement() else { return false }
        return attribute(element, kAXSubroleAttribute) == "AXSecureTextField"
    }

    private static func focusedEditable() -> AXUIElement? {
        guard let element = focusedElement() else { return nil }
        if attribute(element, kAXSubroleAttribute) == "AXSecureTextField" { return nil }
        guard let role = attribute(element, kAXRoleAttribute), roles.contains(role) else { return nil }
        guard settable(element, kAXSelectedTextAttribute),
              settable(element, kAXSelectedTextRangeAttribute)
        else { return nil }
        if insideWeb(element) { return nil }
        return element
    }

    private static func focusedElement() -> AXUIElement? {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, timeout)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID()
        else { return nil }
        return unsafeDowncast(value, to: AXUIElement.self)
    }

    private static func selection(of element: AXUIElement) -> CFRange? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXValueGetTypeID()
        else { return nil }
        var range = CFRange()
        guard AXValueGetValue(unsafeDowncast(value, to: AXValue.self), .cfRange, &range) else { return nil }
        return range
    }

    private static func text(of element: AXUIElement, range: CFRange) -> String? {
        guard range.length > 0 else { return "" }
        var query = range
        guard let parameter = AXValueCreate(.cfRange, &query) else { return nil }
        var value: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(
            element,
            kAXStringForRangeParameterizedAttribute as CFString,
            parameter,
            &value
        ) == .success else { return nil }
        return value as? String
    }

    private static func select(_ element: AXUIElement, range: CFRange) -> Bool {
        var range = range
        guard let value = AXValueCreate(.cfRange, &range) else { return false }
        return AXUIElementSetAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, value) == .success
    }

    private static func settable(_ element: AXUIElement, _ attribute: String) -> Bool {
        var flag: DarwinBoolean = false
        return AXUIElementIsAttributeSettable(element, attribute as CFString, &flag) == .success && flag.boolValue
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value as? String
    }

    private static func insideWeb(_ element: AXUIElement) -> Bool {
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
}
