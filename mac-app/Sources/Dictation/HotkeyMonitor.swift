import AppKit
import DictationCore

/// Watches the keyboard through a Quartz event tap: a true press and release
/// of the dictation key, plus every other key press. It never changes or
/// swallows an event. Needs Accessibility permission.
final class HotkeyMonitor {
    var modifier: HotkeyModifier = .rightalt { didSet { if modifier != oldValue { down = false } } }
    var onPress: (() -> Void)?
    var onRelease: (() -> Void)?
    /// Any other key going down: cancels a recording, or tracks typing.
    var onKeyDown: ((CGEvent) -> Void)?

    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var down = false

    var isRunning: Bool { tap != nil }

    /// Returns false when macOS refuses the tap (no Accessibility permission).
    @discardableResult
    func start() -> Bool {
        if tap != nil { return true }
        let mask = (CGEventMask(1) << CGEventType.flagsChanged.rawValue)
            | (CGEventMask(1) << CGEventType.keyDown.rawValue)
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: mask, callback: hotkeyTapCallback,
            userInfo: Unmanaged.passUnretained(self).toOpaque())
        else { return false }
        self.tap = tap
        source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    func stop() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        tap = nil
        source = nil
        down = false
    }

    private var flag: CGEventFlags {
        switch modifier {
        case .rightalt: return .maskAlternate
        case .rightcmd: return .maskCommand
        case .rightctrl: return .maskControl
        case .rightshift: return .maskShift
        case .fn: return .maskSecondaryFn
        }
    }

    fileprivate func handle(type: CGEventType, event: CGEvent) {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            // macOS switches a tap off if it's slow; switch it back on.
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
        case .flagsChanged:
            guard event.getIntegerValueField(.keyboardEventKeycode) == modifier.keyCode else { return }
            if !down && event.flags.contains(flag) {
                down = true
                onPress?()
            } else if down {
                down = false
                onRelease?()
            }
        case .keyDown:
            onKeyDown?(event)
        default:
            break
        }
    }
}

// Runs on the main run loop, so the handlers run on the main thread.
private func hotkeyTapCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
                               refcon: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    if let refcon {
        Unmanaged<HotkeyMonitor>.fromOpaque(refcon).takeUnretainedValue().handle(type: type, event: event)
    }
    return Unmanaged.passUnretained(event)
}
