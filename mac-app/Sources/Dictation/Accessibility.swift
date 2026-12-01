import AppKit
import ApplicationServices

/// The app and window that had focus when recording started.
struct FocusTarget {
    var pid: pid_t?
    var window: AXUIElement?

    func sameAs(_ other: FocusTarget) -> Bool {
        guard let pid, pid == other.pid else { return false }
        switch (window, other.window) {
        case (nil, nil): return true
        case let (a?, b?): return CFEqual(a, b)
        default: return false
        }
    }
}

/// macOS Accessibility: the permission, and reading the text before the
/// cursor. It never touches the clipboard or presses keys.
enum AX {
    static var isTrusted: Bool { AXIsProcessTrusted() }

    /// Shows macOS's own prompt that sends you to System Settings.
    static func promptForTrust() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    static func openSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value
    }

    private static func element(_ value: CFTypeRef?) -> AXUIElement? {
        guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    static func focusedTarget() -> FocusTarget {
        guard let app = NSWorkspace.shared.frontmostApplication else { return FocusTarget() }
        let appElement = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(appElement, 0.25)
        let window = element(attribute(appElement, kAXFocusedWindowAttribute))
        return FocusTarget(pid: app.processIdentifier, window: window)
    }

    /// Up to maxChars characters before the cursor in the focused text field,
    /// and whether they were cut short. "" when the cursor is at the start;
    /// nil when the app doesn't expose its text this way (many browsers and
    /// Electron apps) or the field is a password field.
    static func textBeforeCursor(maxChars: Int) -> (text: String, cut: Bool)? {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.25) // don't hang on a busy app
        guard let el = element(attribute(system, kAXFocusedUIElementAttribute)) else { return nil }
        let role = attribute(el, kAXRoleAttribute) as? String
        let subrole = attribute(el, kAXSubroleAttribute) as? String
        if role == "AXSecureTextField" || subrole == "AXSecureTextField" { return nil }

        guard let rangeValue = attribute(el, kAXSelectedTextRangeAttribute),
              CFGetTypeID(rangeValue) == AXValueGetTypeID() else { return nil }
        var range = CFRange()
        guard AXValueGetValue(rangeValue as! AXValue, .cfRange, &range), range.location >= 0 else { return nil }
        if range.location == 0 { return ("", false) }

        // Accessibility counts in UTF-16 units; close enough for a limit.
        let start = max(0, range.location - maxChars)
        var wanted = CFRange(location: start, length: range.location - start)
        var text: String?
        if let param = AXValueCreate(.cfRange, &wanted) {
            var value: CFTypeRef?
            if AXUIElementCopyParameterizedAttributeValue(
                el, kAXStringForRangeParameterizedAttribute as CFString, param, &value) == .success {
                text = value as? String
            }
        }
        var cut = start > 0
        if text == nil, let whole = attribute(el, kAXValueAttribute) as? String {
            let ns = whole as NSString
            text = ns.substring(to: min(range.location, ns.length))
            cut = false
        }
        guard var result = text else { return nil }
        if result.count > maxChars {
            result = String(result.suffix(maxChars))
            cut = true
        }
        return (result, cut)
    }
}
