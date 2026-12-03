import Foundation

/// Where the app keeps its files: the settings, prompt and vocabulary.
public enum Paths {
    public static var home: URL { FileManager.default.homeDirectoryForCurrentUser }
    public static var configDir: URL { home.appendingPathComponent(".config/dictation") }
    public static var configFile: URL { configDir.appendingPathComponent("config.json") }
    public static var modelsDir: URL { home.appendingPathComponent(".dictation/models") }
    public static var logsDir: URL { home.appendingPathComponent("Library/Logs/Dictation") }

    /// Expands a leading ~ to the home folder.
    public static func expand(_ path: String) -> URL {
        if path == "~" { return home }
        if path.hasPrefix("~/") { return home.appendingPathComponent(String(path.dropFirst(2))) }
        return URL(fileURLWithPath: path)
    }
}

public enum CleanupBackend: String, CaseIterable {
    case llama, apple, anthropic, none

    public var title: String {
        switch self {
        case .llama: return "Local model (llama.cpp)"
        case .apple: return "Apple's on-device model"
        case .anthropic: return "Claude Haiku (sends text to Anthropic)"
        case .none: return "Off: paste the raw transcript"
        }
    }

    /// Only Claude sends anything off the Mac.
    public var isLocal: Bool { self != .anthropic }
}

/// What turns speech into text. Both answer on transcribe_url with the
/// same API, so the rest of the pipeline doesn't change.
public enum Transcriber: String, CaseIterable {
    case whisper, parakeet

    public var title: String {
        switch self {
        case .whisper: return "Whisper (whisper.cpp)"
        case .parakeet: return "Parakeet (English only)"
        }
    }
}

/// Keys you hold on their own to dictate.
public enum HotkeyModifier: String, CaseIterable {
    case rightalt, rightcmd, rightctrl, rightshift, fn

    public var title: String {
        switch self {
        case .rightalt: return "Right Option"
        case .rightcmd: return "Right Command"
        case .rightctrl: return "Right Control"
        case .rightshift: return "Right Shift"
        case .fn: return "Fn"
        }
    }

    /// The virtual key code macOS reports in flagsChanged events.
    public var keyCode: Int64 {
        switch self {
        case .rightalt: return 61
        case .rightcmd: return 54
        case .rightctrl: return 62
        case .rightshift: return 60
        case .fn: return 63
        }
    }
}

/// The settings in ~/.config/dictation/config.json. Keys and defaults match
/// the original shell version, so older files still load; the last few were
/// added with the app.
public struct DictationConfig: Equatable {
    public var hotkey: HotkeyModifier = .rightalt
    public var minSeconds: Double = 0.3
    public var maxSeconds: Double = 300
    public var sounds = true
    public var restoreClipboardAfter: Double = 0.5
    public var overlay = true
    public var overlayPosition = "bottom"
    public var transcribeURL = URL(string: "http://127.0.0.1:8178/inference")!
    public var language = "en"
    public var cursorContext = true
    public var vocabularyPath = "~/.config/dictation/vocabulary.txt"
    public var whisperPromptChars = 500
    public var vocabulary = ""
    public var cleanup: CleanupBackend = .llama
    public var llamaURL = URL(string: "http://127.0.0.1:8179/v1/chat/completions")!
    public var claudeModel = "claude-haiku-5-5"
    public var effort = "low"
    public var apiTimeout: Double = 5
    public var keychainService = "anthropic-dictation"
    public var promptPath = "~/.config/dictation/prompt.md"
    public var appleGuardrails = "permissive"

    // Used only by the app.
    /// Start and stop the transcription server and llama-server itself.
    public var manageServers = true
    public var transcriber: Transcriber = .whisper
    /// Did config.json name a transcriber? If not, `ConfigStore.load()` picks
    /// Parakeet once it's set up and Whisper until then.
    public var transcriberChosen = false
    /// The Python that has parakeet-mlx installed; the virtual environment
    /// the README's Parakeet instructions make.
    public var parakeetPython = "~/.dictation/venv/bin/python"
    public var parakeetModel = "mlx-community/parakeet-tdt-0.6b-v2"
    public var whisperModelPath = "~/.dictation/models/ggml-large-v3-turbo.bin"
    public var whisperModelURL = "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3-turbo.bin"
    /// Hugging Face repo and quantization, as llama-server's -hf takes them.
    public var llamaModel = LocalModel.gemma.spec
    /// A .gguf file to use instead of looking one up from llamaModel.
    public var llamaModelPath: String?

    public init() {}

    /// Did config.json ask for a chord ({"mods": ..., "key": ...})? The app
    /// supports single held keys only, so it falls back to Right Option.
    public var unsupportedHotkey = false

    /// Builds the settings from config.json's contents. Unknown keys and
    /// wrong types are ignored; missing keys keep their defaults.
    public init(json: [String: Any]) {
        if let h = json["hotkey"] as? [String: Any] {
            if let m = h["modifier"] as? String, let mod = HotkeyModifier(rawValue: m) {
                hotkey = mod
            } else {
                unsupportedHotkey = true
            }
        }
        minSeconds = json.double("min_seconds") ?? minSeconds
        maxSeconds = json.double("max_seconds") ?? maxSeconds
        sounds = json["sounds"] as? Bool ?? sounds
        restoreClipboardAfter = json.double("restore_clipboard_after_seconds") ?? restoreClipboardAfter
        overlay = json["overlay"] as? Bool ?? overlay
        overlayPosition = json["overlay_position"] as? String ?? overlayPosition
        if let s = json["transcribe_url"] as? String, let u = URL(string: s) { transcribeURL = u }
        language = json["language"] as? String ?? language
        cursorContext = json["cursor_context"] as? Bool ?? cursorContext
        vocabularyPath = json["vocabulary_path"] as? String ?? vocabularyPath
        whisperPromptChars = json.int("whisper_prompt_chars") ?? whisperPromptChars
        vocabulary = json["vocabulary"] as? String ?? vocabulary
        // "cleanup" was true/false in the first version: true meant Claude.
        switch json["cleanup"] {
        case let b as Bool: cleanup = b ? .anthropic : .none
        case let s as String: cleanup = CleanupBackend(rawValue: s) ?? .llama
        default: break
        }
        if let s = json["llama_url"] as? String, let u = URL(string: s) { llamaURL = u }
        claudeModel = json["claude_model"] as? String ?? claudeModel
        effort = json["effort"] as? String ?? effort
        apiTimeout = json.double("api_timeout_seconds") ?? apiTimeout
        keychainService = json["keychain_service"] as? String ?? keychainService
        promptPath = json["prompt_path"] as? String ?? promptPath
        appleGuardrails = json["apple_guardrails"] as? String ?? appleGuardrails
        manageServers = json["manage_servers"] as? Bool ?? manageServers
        if let s = json["transcriber"] as? String, let t = Transcriber(rawValue: s) {
            transcriber = t
            transcriberChosen = true
        }
        parakeetPython = json["parakeet_python"] as? String ?? parakeetPython
        parakeetModel = json["parakeet_model"] as? String ?? parakeetModel
        whisperModelPath = json["whisper_model_path"] as? String ?? whisperModelPath
        whisperModelURL = json["whisper_model_url"] as? String ?? whisperModelURL
        llamaModel = json["llama_model"] as? String ?? llamaModel
        llamaModelPath = json["llama_model_path"] as? String
    }

    /// Text before the cursor goes only to Whisper and the local cleanup
    /// models, never to Claude.
    public var usesCursorContext: Bool { cursorContext && cleanup.isLocal }

    /// With no transcriber in config.json, Parakeet is the default once it's
    /// set up (its Python and model are in place); until then, Whisper, which
    /// the app can download itself.
    public mutating func applyDefaultTranscriber(parakeetReady: Bool) {
        if !transcriberChosen { transcriber = parakeetReady ? .parakeet : .whisper }
    }

    /// The menu's entry for the local cleanup model, or nil for a model the
    /// menu doesn't list or a .gguf named by llama_model_path.
    public var localModel: LocalModel? {
        llamaModelPath == nil ? LocalModel.all.first { $0.spec == llamaModel } : nil
    }

    /// Does the cleanup need llama-server running?
    public var needsLlama: Bool { cleanup == .llama }
}

private extension Dictionary where Key == String, Value == Any {
    func double(_ key: String) -> Double? { (self[key] as? NSNumber)?.doubleValue }
    func int(_ key: String) -> Int? { (self[key] as? NSNumber)?.intValue }
}

/// Reads and writes config.json.
public struct ConfigStore {
    public let url: URL

    public init(url: URL = Paths.configFile) { self.url = url }

    /// The file as a dictionary; empty if it's missing or unreadable.
    public func readJSON() -> [String: Any] {
        guard let data = try? Data(contentsOf: url),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return [:] }
        return obj
    }

    public func load() -> DictationConfig {
        var config = DictationConfig(json: readJSON())
        config.applyDefaultTranscriber(
            parakeetReady: Parakeet.isReady(python: config.parakeetPython, model: config.parakeetModel))
        return config
    }

    /// Sets one key and writes the file back. The other keys keep their
    /// values, but the file is rewritten with sorted keys, so its layout
    /// changes the first time the app saves a setting.
    public func set(_ key: String, _ value: Any?) throws {
        var obj = readJSON()
        obj[key] = value
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        let data = try JSONSerialization.data(
            withJSONObject: obj, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try data.write(to: url, options: .atomic)
    }

    /// Copies a file from the app's resources into place unless one is
    /// already there, so your edits are never overwritten.
    public static func installIfMissing(from source: URL?, to dest: URL) {
        let fm = FileManager.default
        guard let source, !fm.fileExists(atPath: dest.path) else { return }
        try? fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? fm.copyItem(at: source, to: dest)
    }
}
