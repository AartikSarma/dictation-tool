import AppKit
import UniformTypeIdentifiers
import DictationCore

/// A menu item that runs a closure.
final class ActionItem: NSMenuItem {
    private let handler: () -> Void

    init(_ title: String, checked: Bool = false, enabled: Bool = true, _ handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
        state = checked ? .on : .off
        isEnabled = enabled
    }

    required init(coder: NSCoder) { fatalError("not used") }

    @objc private func run() { handler() }
}

/// The microphone in the menu bar: an outline when idle, red while
/// recording, orange while it works, crossed out while paused. Its menu
/// holds the common settings and the server control; Settings… has the rest,
/// including launch at login and the setup window.
@MainActor
final class StatusMenu: NSObject, NSMenuDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private unowned let controller: DictationController

    init(controller: DictationController) {
        self.controller = controller
        super.init()
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = self
        item.menu = menu
        refresh()
    }

    private func icon(_ symbol: String, color: NSColor?) -> NSImage? {
        guard var image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Dictation") else { return nil }
        if let color, let tinted = image.withSymbolConfiguration(.init(paletteColors: [color])) {
            image = tinted
            image.isTemplate = false
        } else {
            image.isTemplate = true // macOS colours it to match the menu bar
        }
        return image
    }

    func refresh() {
        guard let button = item.button else { return }
        let image: NSImage?
        switch controller.state {
        case .recording: image = icon("mic.fill", color: .systemRed)
        case .processing: image = icon("mic.fill", color: .systemOrange)
        case .idle:
            image = controller.paused || !controller.hotkeyActive
                ? icon("mic.slash", color: nil) : icon("mic", color: nil)
        }
        button.image = image
        button.toolTip = controller.paused ? "Dictation (paused)" : "Dictation"
    }

    // Built each time the menu opens, so it matches config.json and the
    // servers as they are now.
    func menuNeedsUpdate(_ menu: NSMenu) {
        controller.reloadConfig()
        let c = controller
        let cfg = c.config
        let servers = c.servers
        menu.removeAllItems()

        if !c.hotkeyActive {
            menu.addItem(ActionItem("Needs Accessibility permission…") { c.showSetup() })
        }
        menu.addItem(ActionItem("Servers: \(servers.summary)", enabled: false) {})
        // One item: Stop while any server is running or starting, Start
        // when they're all stopped.
        menu.addItem(ActionItem(servers.anyRunning ? "Stop servers" : "Start servers") { c.toggleServers() })
        menu.addItem(ActionItem("Pause dictation", checked: c.paused) { c.paused.toggle() })
        menu.addItem(.separator())

        let transcribers = NSMenu()
        for t in Transcriber.allCases {
            transcribers.addItem(ActionItem(t.title, checked: cfg.transcriber == t) {
                c.set("transcriber", t.rawValue)
            })
        }
        let transcriberItem = NSMenuItem(title: "Transcription", action: nil, keyEquivalent: "")
        transcriberItem.submenu = transcribers
        menu.addItem(transcriberItem)

        menu.addItem(levelItem(c, cfg))

        let hotkeys = NSMenu()
        for key in HotkeyModifier.allCases {
            hotkeys.addItem(ActionItem("Hold \(key.title)", checked: cfg.hotkey == key) {
                c.set("hotkey", ["modifier": key.rawValue])
            })
        }
        let hotkeyItem = NSMenuItem(title: "Hotkey", action: nil, keyEquivalent: "")
        hotkeyItem.submenu = hotkeys
        menu.addItem(hotkeyItem)

        menu.addItem(ActionItem("Sounds", checked: cfg.sounds) { c.set("sounds", !cfg.sounds) })
        menu.addItem(ActionItem("Show overlay", checked: cfg.overlay) { c.set("overlay", !cfg.overlay) })
        menu.addItem(ActionItem("Use text around cursor", checked: cfg.cursorContext) {
            c.set("cursor_context", !cfg.cursorContext)
        })
        menu.addItem(.separator())

        menu.addItem(ActionItem("Settings…") { c.showSettings() })
        menu.addItem(ActionItem("Edit vocabulary") { Self.openText(Paths.expand(cfg.vocabularyPath)) })
        let prompts = NSMenu()
        for level in CleanupLevel.allCases {
            prompts.addItem(ActionItem(level.title) { c.editPrompt(level) })
        }
        let promptsItem = NSMenuItem(title: "Edit cleanup prompt", action: nil, keyEquivalent: "")
        promptsItem.submenu = prompts
        menu.addItem(promptsItem)
        menu.addItem(ActionItem("Open config") { Self.openText(Paths.configFile) })
        menu.addItem(ActionItem("Open logs") { NSWorkspace.shared.open(Paths.logsDir) })
        menu.addItem(.separator())
        menu.addItem(ActionItem("Quit Dictation") { NSApp.terminate(nil) })
    }

    /// "Cleanup level: Casual in Slack": the level the next dictation into
    /// the app in front would use. Its submenu sets a level for the next
    /// dictation only, or for that app from now on.
    private func levelItem(_ c: DictationController, _ cfg: DictationConfig) -> NSMenuItem {
        let app = c.frontApp
        let appID = app?.bundleIdentifier
        let appName = app?.localizedName ?? "this app"
        let level = c.nextLevel
        var title = "Cleanup level: \(level.title)"
        if c.levelOverride != nil {
            title += " (next dictation)"
        } else if let appID {
            title += " in \(appName)"
            if cfg.appLevels[appID] == nil { title += " (default)" }
        }

        let sub = NSMenu()
        sub.autoenablesItems = false
        sub.addItem(ActionItem("Next dictation only", enabled: false) {})
        for l in CleanupLevel.allCases {
            sub.addItem(ActionItem(l.title, checked: c.levelOverride == l) {
                c.levelOverride = c.levelOverride == l ? nil : l
            })
        }
        if let appID {
            sub.addItem(.separator())
            sub.addItem(ActionItem("Always in \(appName)", enabled: false) {})
            let current = cfg.appLevels[appID]
            sub.addItem(ActionItem("Default (\(cfg.cleanupLevel.title))", checked: current == nil) {
                c.setLevel(nil, forApp: appID)
            })
            for l in CleanupLevel.allCases {
                sub.addItem(ActionItem(l.title, checked: current == l) { c.setLevel(l, forApp: appID) })
            }
        }
        sub.addItem(.separator())
        sub.addItem(ActionItem("Default level and other apps…") { c.showSettings() })

        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = sub
        return item
    }

    /// Opens a text file in TextEdit (or your default text editor),
    /// creating it first if needed.
    static func openText(_ url: URL) {
        let fm = FileManager.default
        if !fm.fileExists(atPath: url.path) {
            try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            fm.createFile(atPath: url.path, contents: url.pathExtension == "json" ? Data("{}\n".utf8) : nil)
        }
        // Like `open -t`: your default editor for plain text.
        let editor = NSWorkspace.shared.urlForApplication(toOpen: UTType.plainText)
            ?? URL(fileURLWithPath: "/System/Applications/TextEdit.app")
        NSWorkspace.shared.open([url], withApplicationAt: editor, configuration: NSWorkspace.OpenConfiguration())
    }
}
