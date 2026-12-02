import AppKit
import AVFoundation
import Combine
import SwiftUI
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
                // Set up from Terminal while this window was open: start it.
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
            Section("Voice memos") {
                Toggle("Transcribe new voice memos", isOn: Binding(
                    get: { cfg.memosEnabled }, set: { set("memos_enabled", $0) }))
                Picker("Recordings", selection: Binding(
                    get: { cfg.memosSource }, set: { set("memos_source", $0.rawValue) })) {
                    ForEach(MemoSource.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                if cfg.memosSource == .voiceMemos {
                    HStack {
                        Text("Reading the Voice Memos app's recordings needs Full Disk Access.")
                            .font(.callout).foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button("Open Settings") { controller.openFullDiskAccessSettings() }
                    }
                } else {
                    HStack {
                        Text(cfg.memosFolder).font(.callout).foregroundColor(.secondary)
                            .lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Button("Choose…") { controller.chooseMemoFolder(); cfg = controller.config }
                    }
                }
                HStack {
                    Text("Save to \(cfg.memosOutputDir)").font(.callout)
                        .lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button("Choose…") { controller.chooseMemoOutputFolder(); cfg = controller.config }
                }
                HStack {
                    Text(cfg.memosAppendFile.map { "Also add each to \($0)" } ?? "Also add each to one file: off")
                        .font(.callout).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    if cfg.memosAppendFile == nil {
                        Button("Choose…") { controller.chooseMemoAppendFile(); cfg = controller.config }
                    } else {
                        Button("Turn off") { set("memos_append_file", nil) }
                    }
                }
                Toggle("Clean up memos with the local cleanup model", isOn: Binding(
                    get: { cfg.memosCleanup && cfg.cleanup.isLocal }, set: { set("memos_cleanup", $0) }))
                    .disabled(!cfg.cleanup.isLocal)
                Text("Memos are transcribed and cleaned up on this Mac and never sent to Claude.")
                    .font(.callout).foregroundColor(.secondary)
            }
            Section("Files") {
                HStack {
                    Button("Edit vocabulary") { StatusMenu.openText(Paths.expand(cfg.vocabularyPath)) }
                    Button("Edit cleanup prompt") { StatusMenu.openText(Paths.expand(cfg.promptPath)) }
                    Button("Open config") { StatusMenu.openText(Paths.configFile) }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .padding(.vertical, 8)
    }
}
