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

    /// What Accessibility can read around the cursor in the focused text
    /// field. `before` ends at the cursor; `after` starts where the pasted
    /// text will end (after any selected text, which the paste replaces).
    /// Each is "" at the edge of the field, and `cut` says it was cut short.
    struct Surroundings {
        var before: String
        var beforeCut: Bool
        /// nil when the app gives the text before the cursor but not after.
        var after: String?
        var afterCut: Bool
    }

    /// Up to maxBefore characters before the cursor and maxAfter after it.
    /// nil when the app doesn't expose its text this way (many browsers and
    /// Electron apps) or the field is a password field.
    static func textAroundCursor(maxBefore: Int, maxAfter: Int) -> Surroundings? {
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
        let selectionEnd = range.location + max(range.length, 0)

        // The whole value, read once and only if a ranged read fails.
        var wholeValue: NSString?
        var triedWhole = false
        func whole() -> NSString? {
            if !triedWhole {
                triedWhole = true
                wholeValue = (attribute(el, kAXValueAttribute) as? String).map { $0 as NSString }
            }
            return wholeValue
        }

        // Accessibility counts in UTF-16 units; close enough for a limit.
        func read(_ location: Int, _ length: Int) -> String? {
            if length <= 0 { return "" }
            var wanted = CFRange(location: location, length: length)
            if let param = AXValueCreate(.cfRange, &wanted) {
                var value: CFTypeRef?
                if AXUIElementCopyParameterizedAttributeValue(
                    el, kAXStringForRangeParameterizedAttribute as CFString, param, &value) == .success,
                   let text = value as? String {
                    return text
                }
            }
            guard let ns = whole(), location <= ns.length else { return nil }
            return ns.substring(with: NSRange(location: location, length: min(length, ns.length - location)))
        }

        // Before the cursor.
        let start = max(0, range.location - maxBefore)
        guard var before = read(start, range.location - start) else { return nil }
        var beforeCut = start > 0
        if before.count > maxBefore {
            before = String(before.suffix(maxBefore))
            beforeCut = true
        }

        // After the cursor (or the selection). The field's length comes from
        // its character count, or from its whole value.
        var after: String?
        var afterCut = false
        let total = (attribute(el, kAXNumberOfCharactersAttribute) as? NSNumber)?.intValue ?? whole()?.length
        if let total {
            let length = min(maxAfter, max(0, total - selectionEnd))
            if var text = read(selectionEnd, length) {
                afterCut = selectionEnd + length < total
                if text.count > maxAfter {
                    text = String(text.prefix(maxAfter))
                    afterCut = true
                }
                after = text
            }
        }
        return Surroundings(before: before, beforeCut: beforeCut, after: after, afterCut: afterCut)
    }
}
