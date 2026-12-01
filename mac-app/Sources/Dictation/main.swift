import AppKit

// A menu bar app: no Dock icon, no main window. LSUIElement in Info.plist
// does the same for the built .app; this covers `swift run` too.
MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    withExtendedLifetime(delegate) { app.run() }
}
