import Foundation

/// What one dictation came to.
public enum DictationOutcome: Equatable {
    /// Cleaned text to paste.
    case cleaned(String)
    /// The raw transcript to paste, and why the cleanup was skipped.
    case raw(String, reason: String)
    /// Whisper heard nothing.
    case noSpeech
    /// The transcription server isn't running.
    case transcriberDown
    /// Transcription failed for another reason.
    case failed(String)

    public var text: String? {
        switch self {
        case .cleaned(let t), .raw(let t, _): return t
        default: return nil
        }
    }
}

/// Everything one dictation needs besides the audio.
public struct DictationInputs {
    public var config: DictationConfig
    public var vocabulary: Vocabulary
    /// prompt.md, or nil if it couldn't be read.
    public var prompt: String?
    /// The text before the cursor, already limited to local backends.
    public var context: String?
    /// The cleanup backend, or nil for none (or when it couldn't be set up,
    /// with the reason in `cleanupUnavailable`).
    public var cleaner: CleanupClient?
    public var cleanupUnavailable: String?

    public init(config: DictationConfig, vocabulary: Vocabulary, prompt: String?, context: String?,
                cleaner: CleanupClient?, cleanupUnavailable: String? = nil) {
        self.config = config
        self.vocabulary = vocabulary
        self.prompt = prompt
        self.context = context
        self.cleaner = cleaner
        self.cleanupUnavailable = cleanupUnavailable
    }
}

/// Transcribes a clip and cleans it up, falling back to the raw transcript
/// whenever the cleanup fails, times out or drifts. Same steps as dictate.sh.
public struct DictationPipeline {
    public typealias Transcribe = (_ wav: Data, _ language: String, _ prompt: String) async throws -> String

    private let transcribe: Transcribe
    /// Timing and fallback reasons; never the text itself.
    public var log: (String) -> Void = { _ in }

    public init(transcribe: @escaping Transcribe) { self.transcribe = transcribe }

    public init(whisper: WhisperClient) {
        self.transcribe = { wav, language, prompt in
            try await whisper.transcribe(wav: wav, language: language, prompt: prompt)
        }
    }

    public func run(wav: Data, inputs: DictationInputs) async -> DictationOutcome {
        let cfg = inputs.config
        let whisperPrompt = inputs.vocabulary.whisperPrompt(maxChars: cfg.whisperPromptChars,
                                                            context: inputs.context)
        let t0 = Date()
        let rawText: String
        do {
            rawText = try await transcribe(wav, cfg.language, whisperPrompt)
        } catch let e as StepError where e.kind == .unreachable {
            log(e.description)
            return .transcriberDown
        } catch {
            log("\(error)")
            return .failed("\(error)")
        }
        let tTranscribe = Date().timeIntervalSince(t0)
        let raw = TextRules.cleanTranscript(rawText)
        if raw.isEmpty {
            log(String(format: "no speech found (transcribe %.2fs)", tTranscribe))
            return .noSpeech
        }

        func fallback(_ reason: String) -> DictationOutcome {
            log(String(format: "%@; pasting raw transcript (transcribe %.2fs)", reason, tTranscribe))
            return .raw(raw, reason: reason)
        }

        guard let cleaner = inputs.cleaner else {
            return fallback(inputs.cleanupUnavailable ?? "cleanup is off")
        }
        guard let system = inputs.prompt else { return fallback("cannot read the cleanup prompt") }
        let message = TextRules.cleanupMessage(transcript: raw, context: inputs.context,
                                               hints: inputs.vocabulary.hints)

        let t1 = Date()
        var clean: String
        do {
            clean = try await withTimeout(cfg.apiTimeout, what: cleaner.name) {
                try await cleaner.clean(system: system, message: message)
            }
        } catch {
            return fallback("\(error)")
        }
        if cleaner.isSmallLocalModel {
            clean = TextRules.stripLocalOutput(clean)
            if let problem = TextRules.localOutputProblem(raw: raw, clean: clean) {
                return fallback("\(cleaner.name) \(problem)")
            }
        }
        if clean.isEmpty { return fallback("cleanup returned no text") }
        if TextRules.isTooLong(raw: raw, clean: clean) {
            return fallback("cleanup was much longer than the transcript")
        }
        log(String(format: "transcribe %.2fs, cleanup %.2fs (%@)", tTranscribe,
                   Date().timeIntervalSince(t1), cleaner.name))
        return .cleaned(clean)
    }
}
