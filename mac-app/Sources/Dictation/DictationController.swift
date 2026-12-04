import AppKit
import AVFoundation
import ServiceManagement
import DictationCore

/// Hold a key, speak, let go: the cleaned-up text is pasted at the cursor.
/// This ties the hotkey, microphone, servers, pipeline and paste together.
@MainActor
final class DictationController {
    enum State { case idle, recording, processing }

    private(set) var state: State = .idle { didSet { menu?.refresh() } }
    let store = ConfigStore()
    private(set) var config: DictationConfig
    let servers: ServerManager
    let models: ModelSetup
    let overlay = OverlayController()
    weak var menu: StatusMenu?

    private let hotkey = HotkeyMonitor()
    private var recorder: Recorder?
    private var startedAt = Date()
    private var maxTimer: Timer?
    private var trustTimer: Timer?
    private var context: String?
    private var following: String?
    private var spaceBefore = false
    private var spaceAfter = false
    private var target = FocusTarget()
    private var lastPaste: LastPaste?
    /// The cleanup level for this dictation, chosen when recording starts.
    private var level: CleanupLevel = .standard
    private var setupWindow: NSWindow?
    private var settingsWindow: NSWindow?

    /// The last paste, standing in for the text before the cursor when an
    /// app hides it: dictating again in the same window within 10 minutes,
    /// with no space typed since, most likely carries on where it ended.
    private struct LastPaste {
        var target: FocusTarget
        var at: Date
        var endsInSpace: Bool
    }

    init() {
        let config = ConfigStore().load()
        self.config = config
        servers = ServerManager(config: config)
        models = ModelSetup(config: config, servers: servers)
        servers.onChange = { [weak self] in self?.menu?.refresh() }
        models.onDownloaded = { [weak self] kind in
            guard let self else { return }
            Task { await self.servers.start(kind) }
        }
        hotkey.onPress = { [weak self] in self?.startRecording() }
        hotkey.onRelease = { [weak self] in self?.stopRecording(cancel: false) }
        hotkey.onKeyDown = { [weak self] event in self?.keyDown(event) }
    }

    // MARK: Starting up

    func start() {
        forgetRetiredSettings()
        installDefaultFiles()
        reloadConfig()
        bindHotkey()
        Task { await servers.startAll() }
    }

    /// Puts the three cleanup prompts and a starter vocabulary in
    /// ~/.config/dictation unless they're already there, and brings a prompt
    /// up to date if you never edited it. Your edits are never overwritten.
    private func installDefaultFiles() {
        for level in CleanupLevel.allCases {
            let source = Bundle.main.url(forResource: level.resourceName, withExtension: "md")
            let dest = Paths.expand(config.promptPath(for: level))
            ConfigStore.updateIfUnedited(from: source, to: dest, earlier: level.earlierPrompts)
            ConfigStore.installIfMissing(from: source, to: dest)
        }
        ConfigStore.installIfMissing(from: Bundle.main.url(forResource: "vocabulary.example", withExtension: "txt"),
                                     to: Paths.expand(config.vocabularyPath))
    }

    /// Takes settings for cleanup choices the app no longer offers (Claude,
    /// Apple's model, off, other local models) out of config.json. They're
    /// already ignored; Gemma 4 E4B is the only cleanup.
    private func forgetRetiredSettings() {
        let json = store.readJSON()
        for key in DictationConfig.retiredKeys where json[key] != nil {
            try? store.set(key, nil)
            Log.info("\(key) is no longer a setting; cleanup uses \(LocalModel.gemma.title)")
        }
    }

    /// The hotkey needs Accessibility permission; until it's granted, check
    /// again every two seconds.
    private func bindHotkey() {
        hotkey.modifier = config.hotkey
        if hotkey.start() {
            trustTimer?.invalidate()
            trustTimer = nil
            return
        }
        guard trustTimer == nil else { return }
        trustTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, AX.isTrusted else { return }
                self.bindHotkey()
                self.menu?.refresh()
            }
        }
    }

    var hotkeyActive: Bool { hotkey.isRunning }

    var microphoneAllowed: Bool { AVCaptureDevice.authorizationStatus(for: .audio) == .authorized }

    var needsSetup: Bool {
        let transcriberReady = config.transcriber == .parakeet ? servers.parakeetReady : models.whisper == .present
        return !microphoneAllowed || !AX.isTrusted || !transcriberReady
            || models.llama != .present
    }

    func reloadConfig() {
        let before = config.transcriber
        var next = store.load()
        // With no transcriber chosen, Parakeet becomes the default the moment
        // it's set up. Switch servers then, but not in the middle of a
        // dictation: keep the old one until the app is idle.
        let autoSwitch = !next.transcriberChosen && next.transcriber != before
        if autoSwitch && state != .idle { next.transcriber = before }
        config = next
        servers.config = config
        models.config = config
        models.refresh()
        overlay.position = config.overlayPosition
        overlay.enabled = config.overlay
        hotkey.modifier = config.hotkey
        menu?.refresh()
        if autoSwitch && state == .idle {
            Log.info("Parakeet is set up; switching to it")
            Task { await servers.restartTranscriber() }
        }
    }

    /// Sets one key in config.json and applies it at once.
    func set(_ key: String, _ value: Any?) {
        guard state == .idle else { NSSound.beep(); return }
        do {
            try store.set(key, value)
        } catch {
            Log.info("couldn't write config.json: \(error)")
            NSSound.beep()
            return
        }
        reloadConfig()
        if key == "transcriber" { Task { await servers.restartTranscriber() } }
    }

    // MARK: Cleanup levels

    /// A level for the next dictation only, chosen from the menu; nil to use
    /// the app's level.
    var levelOverride: CleanupLevel? { didSet { menu?.refresh() } }

    /// The app in front, unless it's Dictation itself (its Settings window).
    var frontApp: NSRunningApplication? {
        let app = NSWorkspace.shared.frontmostApplication
        return app?.bundleIdentifier == Bundle.main.bundleIdentifier ? nil : app
    }

    /// The level the next dictation into the app in front would use.
    var nextLevel: CleanupLevel {
        config.level(forApp: frontApp?.bundleIdentifier, override: levelOverride)
    }

    /// Opens a level's prompt for editing, putting the app's copy in place
    /// first if the file is missing.
    func editPrompt(_ level: CleanupLevel) {
        let url = Paths.expand(config.promptPath(for: level))
        ConfigStore.installIfMissing(from: Bundle.main.url(forResource: level.resourceName, withExtension: "md"),
                                     to: url)
        StatusMenu.openText(url)
    }

    /// Always use `level` in one app, or the default again with nil.
    func setLevel(_ level: CleanupLevel?, forApp bundleID: String) {
        set("app_levels", config.appLevelsJSON(setting: bundleID, to: level))
    }

    // MARK: Pause and login

    var paused: Bool {
        get { UserDefaults.standard.bool(forKey: "paused") }
        set {
            UserDefaults.standard.set(newValue, forKey: "paused")
            if newValue && state == .recording { stopRecording(cancel: true) }
            menu?.refresh()
        }
    }

    var launchAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            do {
                if newValue { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            } catch {
                Log.info("launch at login: \(error)")
            }
            menu?.refresh()
        }
    }

    // MARK: Recording

    func startRecording() {
        guard state == .idle, !paused else { return }
        if !microphoneAllowed {
            showSetup()
            return
        }
        if !servers.transcriberUsable {
            overlay.flash(servers.state(.whisper) == .starting ? .starting : .stopped)
            Task { await servers.refresh() } // it may have been started from Terminal
            return
        }
        reloadConfig() // read the settings on every dictation
        let rec = Recorder()
        rec.onLevel = { [weak self] level in self?.overlay.level(level) }
        do {
            try rec.start()
        } catch {
            Log.info("couldn't start recording: \(error)")
            overlay.flash(.failed)
            return
        }
        recorder = rec
        startedAt = Date()
        level = nextLevel
        state = .recording
        overlay.recording()
        if config.sounds { NSSound(named: "Tink")?.play() }
        captureContext() // after the mic is open, so a slow app costs no audio
        maxTimer = Timer.scheduledTimer(withTimeInterval: config.maxSeconds, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.stopRecording(cancel: false) }
        }
    }

    func stopRecording(cancel: Bool) {
        guard state == .recording, let rec = recorder else { return }
        maxTimer?.invalidate()
        maxTimer = nil
        recorder = nil
        let samples = rec.stop()
        let held = Date().timeIntervalSince(startedAt)
        if cancel || held < config.minSeconds {
            finish(nil)
            return
        }
        state = .processing
        overlay.working()
        if levelOverride != nil {
            Log.info("cleanup level \(level.rawValue) for this dictation only")
            levelOverride = nil
        }
        let wav = WAV.encode(samples: samples)
        let inputs = makeInputs()
        var pipeline = DictationPipeline(whisper: WhisperClient(url: config.transcribeURL))
        pipeline.log = { Log.info($0) }
        let runner = pipeline
        let releasedAt = Date()
        let levelName = level.rawValue
        Task {
            let outcome = await runner.run(wav: wav, inputs: inputs)
            self.handle(outcome)
            Log.info(String(format: "%.2fs from release to done (%@ level)",
                            Date().timeIntervalSince(releasedAt), levelName))
        }
    }

    private func makeInputs() -> DictationInputs {
        let vocabText = try? String(contentsOf: Paths.expand(config.vocabularyPath), encoding: .utf8)
        let vocabulary = Vocabulary(fileText: vocabText, extra: config.vocabulary)
        let prompt = try? String(contentsOf: Paths.expand(config.promptPath(for: level)), encoding: .utf8)
        return DictationInputs(config: config, vocabulary: vocabulary, prompt: prompt,
                               context: config.cursorContext ? context : nil,
                               following: config.cursorContext ? following : nil,
                               cleaner: LlamaClient(url: config.llamaURL))
    }

    private func handle(_ outcome: DictationOutcome) {
        switch outcome {
        case .cleaned(let text):
            paste(text)
            finish(.done)
        case .raw(let text, _):
            paste(text)
            finish(.raw)
        case .noSpeech:
            finish(.empty)
        case .transcriberDown:
            Task { await servers.refresh() }
            finish(.stopped)
        case .failed:
            finish(.failed)
        }
    }

    private func finish(_ flash: OverlayFlash?) {
        if let flash { overlay.flash(flash) } else { overlay.hide() }
        context = nil
        following = nil
        spaceBefore = false
        spaceAfter = false
        state = .idle
    }

    // MARK: Text around the cursor and spacing

    /// Reads the text before and after the cursor. The spacing needs only
    /// the characters next to the cursor, which are read even with the
    /// context feature off and never leave this function.
    private func captureContext() {
        target = AX.focusedTarget()
        let wantContext = config.cursorContext
        let read = AX.textAroundCursor(maxBefore: wantContext ? 1000 : 2, maxAfter: wantContext ? 500 : 1)
        if let read {
            spaceBefore = TextRules.needsSpaceAfter(read.before)
            spaceAfter = TextRules.needsSpaceBefore(read.after ?? "")
        } else {
            spaceBefore = rememberedSpace()
            spaceAfter = false
        }
        context = wantContext ? TextRules.context(from: read?.before, cut: read?.beforeCut ?? false) : nil
        following = wantContext ? TextRules.following(from: read?.after, cut: read?.afterCut ?? false) : nil
    }

    private func rememberedSpace() -> Bool {
        guard let last = lastPaste, last.target.sameAs(target) else { return false }
        return Date().timeIntervalSince(last.at) <= 600 && !last.endsInSpace
    }

    private func paste(_ text: String) {
        let out = TextRules.withTrailingSpace(TextRules.withLeadingSpace(text, needed: spaceBefore),
                                              needed: spaceAfter)
        if target.pid != nil {
            lastPaste = LastPaste(target: target, at: Date(),
                                  endsInSpace: out.last?.isWhitespace ?? false)
        }
        Paster.paste(out, restoreAfter: config.restoreClipboardAfter)
    }

    // Space, Return, Enter, Tab
    private static let keepSpace: Set<Int64> = [49, 36, 76, 48]
    // Delete, forward delete, Escape, arrows, Home, End, Page Up/Down
    private static let forget: Set<Int64> = [51, 117, 53, 123, 124, 125, 126, 115, 119, 116, 121]

    /// Any other key while the dictation key is held means it's part of a
    /// shortcut (or a typed character): drop the recording. Otherwise keep
    /// the last-paste memory honest as you type.
    private func keyDown(_ event: CGEvent) {
        if state == .recording {
            stopRecording(cancel: true)
            return
        }
        guard var last = lastPaste else { return }
        let code = event.getIntegerValueField(.keyboardEventKeycode)
        let flags = event.flags
        // Our own ⌘V arrives here just after the paste; it changes nothing.
        if code == 9 && flags.contains(.maskCommand) && Date().timeIntervalSince(last.at) < 2 { return }
        if Self.keepSpace.contains(code) && !flags.contains(.maskCommand) {
            last.endsInSpace = true
        } else if Self.forget.contains(code) || flags.contains(.maskCommand) || flags.contains(.maskControl) {
            lastPaste = nil
            return
        } else {
            last.endsInSpace = false
        }
        lastPaste = last
    }

    // MARK: Windows

    func showSetup() {
        if setupWindow == nil {
            setupWindow = makeWindow(title: "Set up Dictation", view: SetupView(controller: self))
        }
        present(setupWindow)
    }

    /// Built afresh each time it opens, so it shows the settings as they
    /// are now, including edits made to config.json by hand.
    func showSettings() {
        if settingsWindow?.isVisible != true {
            settingsWindow?.close()
            settingsWindow = makeWindow(title: "Dictation Settings", view: SettingsView(controller: self),
                                        size: SettingsView.size)
        }
        present(settingsWindow)
    }

    /// Stops the servers if any is running or starting, and starts them
    /// otherwise: the menu's one server item.
    func toggleServers() {
        if servers.anyRunning {
            servers.stopAll()
        } else {
            Task { await servers.startAll() }
        }
    }

    private func present(_ window: NSWindow?) {
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    /// Called by the setup window as permissions change.
    func permissionsChanged() {
        bindHotkey()
        menu?.refresh()
    }
}
