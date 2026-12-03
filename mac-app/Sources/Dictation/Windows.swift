import AppKit
import AVFoundation
import Combine
import SwiftUI
import UniformTypeIdentifiers
import DictationCore

extension DictationController {
    func makeWindow<V: View>(title: String, view: V) -> NSWindow {
        let window = NSWindow(contentViewController: NSHostingController(rootView: view))
        window.title = title
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.isReleasedWhenClosed = false
        window.center()
        return window
    }
}

private func openPrivacyPane(_ anchor: String) {
    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") {
        NSWorkspace.shared.open(url)
    }
}

/// How to set up Parakeet, with a button that copies the commands.
struct ParakeetHelp: View {
    let config: DictationConfig

    var body: some View {
        let commands = Parakeet.setupCommands(python: config.parakeetPython, model: config.parakeetModel)
        VStack(alignment: .leading, spacing: 6) {
            Text("Parakeet runs under its own Python. Paste these into Terminal once; "
                 + "the last line downloads the model (about 1.2 GB). It runs offline after that.")
                .font(.callout).foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text(commands)
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Button("Copy commands") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(commands + "\n", forType: .string)
            }
        }
    }
}

private func bytes(_ n: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: n, countStyle: .file)
}

// MARK: - First-run setup

/// Walks through what dictation needs: microphone and Accessibility
/// permission, and the two models. Rows tick themselves as things change.
struct SetupView: View {
    let controller: DictationController
    @ObservedObject private var models: ModelSetup
    @ObservedObject private var servers: ServerManager
    @State private var mic = AVCaptureDevice.authorizationStatus(for: .audio)
    @State private var trusted = AX.isTrusted
    @State private var parakeetReady = false
    private let ticker = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    @MainActor init(controller: DictationController) {
        self.controller = controller
        _models = ObservedObject(wrappedValue: controller.models)
        _servers = ObservedObject(wrappedValue: controller.servers)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Hold a key, speak, let go: the text is typed where your cursor is. "
                 + "Speech is transcribed and cleaned up on this Mac.")
                .fixedSize(horizontal: false, vertical: true)

            step(done: mic == .authorized, title: "Microphone",
                 detail: mic == .denied || mic == .restricted
                    ? "Turned off. Turn on Dictation in System Settings › Privacy & Security › Microphone."
                    : "To hear you while you hold the key.") {
                if mic == .notDetermined {
                    Button("Allow") {
                        AVCaptureDevice.requestAccess(for: .audio) { _ in
                            DispatchQueue.main.async { mic = AVCaptureDevice.authorizationStatus(for: .audio) }
                        }
                    }
                } else if mic != .authorized {
                    Button("Open Settings") { openPrivacyPane("Privacy_Microphone") }
                }
            }

            step(done: trusted, title: "Accessibility",
                 detail: "To see the dictation key, paste with ⌘V and read the text before the cursor. "
                    + "Turn on Dictation in the list that opens.") {
                if !trusted {
                    Button("Open Settings") {
                        AX.promptForTrust()
                        AX.openSettings()
                    }
                }
            }

            if controller.config.transcriber == .parakeet {
                step(done: parakeetReady, title: "Speech model",
                     detail: parakeetReady ? "Parakeet (\(controller.config.parakeetModel)). Set up."
                        : "Parakeet isn't set up yet. Choose Whisper under Transcription in the menu, "
                        + "or run the commands below.") { EmptyView() }
                if !parakeetReady { ParakeetHelp(config: controller.config).padding(.leading, 28) }
            } else {
                modelStep(.whisper, title: "Speech model", detail: "Whisper large-v3-turbo, \(models.sizeNote[.whisper] ?? "")")
            }
            if controller.config.needsLlama {
                modelStep(.llama, title: "Cleanup model",
                          detail: "\(controller.config.llamaModel), \(models.sizeNote[.llama] ?? "")")
            }

            Divider()
            HStack {
                Text("Servers: \(servers.summary)").foregroundColor(.secondary)
                Spacer()
                Button("Done") { NSApp.keyWindow?.close() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 540)
        .onAppear { parakeetReady = servers.parakeetReady }
        .onReceive(ticker) { _ in
            mic = AVCaptureDevice.authorizationStatus(for: .audio)
            let ready = servers.parakeetReady
            if ready != parakeetReady {
                parakeetReady = ready
                // Set up from Terminal while this window was open: start it,
                // or switch to it if no speech model was ever chosen.
                controller.reloadConfig()
                if ready && servers.state(.whisper) == .parakeetNotSetUp {
                    Task { await servers.start(.whisper) }
                }
            }
            let now = AX.isTrusted
            if now != trusted {
                trusted = now
                controller.permissionsChanged()
            }
        }
    }

    @ViewBuilder
    private func step<Accessory: View>(done: Bool, title: String, detail: String,
                                       @ViewBuilder accessory: () -> Accessory) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: done ? "checkmark.circle.fill" : "circle")
                .foregroundColor(done ? .green : .secondary)
                .font(.system(size: 18))
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                Text(detail).font(.callout).foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            accessory()
        }
    }

    @ViewBuilder
    private func modelStep(_ kind: ServerManager.Kind, title: String, detail: String) -> some View {
        let status = models.status(kind)
        step(done: status == .present, title: title, detail: modelDetail(status, detail)) {
            switch status {
            case .present:
                EmptyView()
            case .missing, .failed:
                Button("Download") { models.download(kind) }
            case .downloading(let done, let total):
                HStack {
                    if total > 0 {
                        ProgressView(value: Double(done), total: Double(total)).frame(width: 120)
                    } else {
                        ProgressView().controlSize(.small)
                    }
                    Button("Cancel") { models.cancel(kind) }
                }
            }
        }
    }

    private func modelDetail(_ status: ModelSetup.Status, _ detail: String) -> String {
        switch status {
        case .present: return detail + ". Downloaded."
        case .missing: return detail + ". Downloads once from Hugging Face; after that nothing leaves the Mac."
        case .downloading(let done, let total):
            return total > 0 ? "\(bytes(done)) of \(bytes(total))" : "Starting the download…"
        case .failed(let why): return "Download failed: \(why)"
        }
    }
}

// MARK: - Settings

/// The settings window. Every change is written to config.json at once;
/// the same file can be edited by hand.
struct SettingsView: View {
    let controller: DictationController
    @State private var cfg: DictationConfig
    @State private var apiKey = ""
    @State private var keyNote = ""

    @MainActor init(controller: DictationController) {
        self.controller = controller
        _cfg = State(initialValue: controller.config)
    }

    private func set(_ key: String, _ value: Any?) {
        controller.set(key, value)
        cfg = controller.config
    }

    var body: some View {
        Form {
            Section("Dictation") {
                Picker("Hold to talk", selection: Binding(
                    get: { cfg.hotkey }, set: { set("hotkey", ["modifier": $0.rawValue]) })) {
                    ForEach(HotkeyModifier.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Toggle("Sound when recording starts", isOn: Binding(
                    get: { cfg.sounds }, set: { set("sounds", $0) }))
                Toggle("Show the floating pill", isOn: Binding(
                    get: { cfg.overlay }, set: { set("overlay", $0) }))
                Picker("Pill position", selection: Binding(
                    get: { cfg.overlayPosition }, set: { set("overlay_position", $0) })) {
                    Text("Bottom of the screen").tag("bottom")
                    Text("By the pointer").tag("mouse")
                }
                TextField("Language", text: Binding(
                    get: { cfg.language }, set: { set("language", $0) }))
            }
            Section("Transcription") {
                Picker("Speech model", selection: Binding(
                    get: { cfg.transcriber }, set: { set("transcriber", $0.rawValue) })) {
                    ForEach(Transcriber.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                if cfg.transcriber == .parakeet {
                    if controller.servers.parakeetReady {
                        Text("Parakeet ignores the vocabulary prompt; the cleanup model still gets your terms.")
                            .font(.callout).foregroundColor(.secondary)
                    } else {
                        ParakeetHelp(config: cfg)
                    }
                }
            }
            Section("Cleanup") {
                Picker("Cleanup", selection: Binding(
                    get: { cfg.cleanup }, set: { set("cleanup", $0.rawValue) })) {
                    ForEach(CleanupBackend.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Toggle("Use text before the cursor (local cleanup only)", isOn: Binding(
                    get: { cfg.cursorContext }, set: { set("cursor_context", $0) }))
                    .disabled(cfg.cleanup == .anthropic)
                Stepper("Paste the raw transcript after \(Int(cfg.apiTimeout)) s", value: Binding(
                    get: { cfg.apiTimeout }, set: { set("api_timeout_seconds", $0) }), in: 1...60, step: 1)
                if cfg.cleanup == .apple, let why = AppleCleanup.unavailableReason {
                    Text(why).font(.callout).foregroundColor(.orange)
                }
            }
            Section("Cleanup level") {
                Picker("Default level", selection: Binding(
                    get: { cfg.cleanupLevel }, set: { set("cleanup_level", $0.rawValue) })) {
                    ForEach(CleanupLevel.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Text("Standard keeps your words and tone. Formal writes complete sentences without "
                     + "contractions or slang. Casual keeps contractions and short sentences. Every level "
                     + "removes filler words and false starts. Apps listed below use their own level, and "
                     + "the menu bar menu can change it for one dictation.")
                    .font(.callout).foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                AppLevelsTable(apps: cfg.appLevels, defaultLevel: cfg.cleanupLevel) { bundleID, level in
                    controller.setLevel(level, forApp: bundleID)
                    cfg = controller.config
                }
                if cfg.cleanup == .none {
                    Text("Cleanup is off, so the levels don't apply.").font(.callout).foregroundColor(.orange)
                }
            }
            if cfg.cleanup == .anthropic {
                Section("Anthropic API key") {
                    SecureField("Paste a key", text: $apiKey)
                    HStack {
                        Button("Save to Keychain") {
                            let ok = Keychain.save(apiKey.trimmingCharacters(in: .whitespacesAndNewlines),
                                                   service: cfg.keychainService)
                            keyNote = ok ? "Saved." : "Couldn't save the key."
                            apiKey = ""
                        }
                        .disabled(apiKey.trimmingCharacters(in: .whitespaces).isEmpty)
                        Text(keyNote).foregroundColor(.secondary)
                    }
                    Text("Claude gets each transcript. The text before the cursor is never sent.")
                        .font(.callout).foregroundColor(.secondary)
                }
            }
            Section("Files") {
                HStack {
                    Button("Edit vocabulary") { StatusMenu.openText(Paths.expand(cfg.vocabularyPath)) }
                    Menu("Edit cleanup prompt") {
                        ForEach(CleanupLevel.allCases, id: \.self) { level in
                            Button(level.title) { controller.editPrompt(level) }
                        }
                    }
                    .fixedSize()
                    Button("Open config") { StatusMenu.openText(Paths.configFile) }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .padding(.vertical, 8)
    }
}

// MARK: - Per-app levels

/// An app in the per-app table or the Add menu.
struct AppRow: Identifiable {
    let id: String // bundle identifier
    let name: String
}

/// One row per app with its own cleanup level, and a menu to add one from
/// the apps that are running or from Applications.
@MainActor
struct AppLevelsTable: View {
    let apps: [String: CleanupLevel]
    let defaultLevel: CleanupLevel
    /// Sets an app's level, or removes the app with nil.
    let setLevel: (String, CleanupLevel?) -> Void

    private var rows: [AppRow] {
        apps.keys.map { AppRow(id: $0, name: AppInfo.name($0)) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    var body: some View {
        if apps.isEmpty {
            Text("No apps listed yet, so every app uses the default level.")
                .font(.callout).foregroundColor(.secondary)
        }
        ForEach(rows) { row in
            HStack {
                if let icon = AppInfo.icon(row.id) {
                    Image(nsImage: icon).resizable().frame(width: 18, height: 18)
                }
                Text(row.name).lineLimit(1)
                Spacer()
                Picker(row.name, selection: Binding(
                    get: { apps[row.id] ?? defaultLevel }, set: { setLevel(row.id, $0) })) {
                    ForEach(CleanupLevel.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
                Button {
                    setLevel(row.id, nil)
                } label: {
                    Image(systemName: "minus.circle")
                }
                .buttonStyle(.borderless)
                .help("Remove \(row.name); it goes back to the default level")
            }
        }
        Menu("Add an app") {
            let running = AppInfo.runningApps().filter { apps[$0.id] == nil }
            if running.isEmpty {
                Text("No other apps are open")
            }
            ForEach(running) { app in
                Button(app.name) { setLevel(app.id, defaultLevel) }
            }
            Divider()
            Button("Choose from Applications…") {
                if let id = AppInfo.chooseApp() { setLevel(id, apps[id] ?? defaultLevel) }
            }
        }
        .fixedSize()
    }
}

/// Names and icons for apps, looked up by bundle identifier.
@MainActor
enum AppInfo {
    static func url(_ bundleID: String) -> URL? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
    }

    /// The app's name as Finder shows it, or the identifier if it isn't
    /// installed any more.
    static func name(_ bundleID: String) -> String {
        if let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first,
           let name = app.localizedName {
            return name
        }
        guard let url = url(bundleID) else { return bundleID }
        let name = FileManager.default.displayName(atPath: url.path)
        return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
    }

    static func icon(_ bundleID: String) -> NSImage? {
        url(bundleID).map { NSWorkspace.shared.icon(forFile: $0.path) }
    }

    /// Open apps with windows of their own, other than this one.
    static func runningApps() -> [AppRow] {
        var seen = Set<String>()
        return NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .compactMap { app -> AppRow? in
                guard let id = app.bundleIdentifier, id != Bundle.main.bundleIdentifier,
                      seen.insert(id).inserted else { return nil }
                return AppRow(id: id, name: app.localizedName ?? id)
            }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Lets you pick an app in Applications; returns its bundle identifier.
    static func chooseApp() -> String? {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.applicationBundle]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.prompt = "Add"
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return Bundle(url: url)?.bundleIdentifier
    }
}
