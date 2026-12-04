import XCTest
@testable import DictationCore

final class VocabularyTests: XCTestCase {
    let file = ["# my terms", "", "  CLIF  ", "cliff -> CLIF", "SOFA", "  # indented comment", "tok -> ", "ARDS"]
        .joined(separator: "\r\n") + "\r\nqSOFA"

    func testTermsInFileOrderWithoutRepeats() {
        let v = Vocabulary(fileText: file, extra: "PEEP, ARDS")
        XCTAssertEqual(v.terms, ["CLIF", "SOFA", "ARDS", "qSOFA", "PEEP"])
        XCTAssertEqual(v.whisperPrompt(maxChars: 500, context: nil), "CLIF, SOFA, ARDS, qSOFA, PEEP")
    }

    func testHintsCarryTermsAndMishearings() {
        let v = Vocabulary(fileText: file, extra: "PEEP")
        XCTAssertEqual(v.hints, "CLIF, SOFA, ARDS, qSOFA, PEEP\nCLIF is often misheard as \"cliff\"; write CLIF when context fits.")
    }

    func testWhisperPromptIsCutBetweenTerms() {
        let v = Vocabulary(fileText: file, extra: "PEEP")
        XCTAssertEqual(v.whisperPrompt(maxChars: 16, context: nil), "CLIF, SOFA, ARDS")
    }

    func testContextFillsTheRoomLeft() {
        let v = Vocabulary(fileText: "ARDS\nPEEP")
        let ctx = "Notes for Dr. Okafor:\nthe patient on ECMO"
        XCTAssertEqual(v.whisperPrompt(maxChars: 500, context: ctx),
                       "ARDS, PEEP Notes for Dr. Okafor: the patient on ECMO")
        XCTAssertEqual(v.whisperPrompt(maxChars: 40, context: ctx), "ARDS, PEEP Okafor: the patient on ECMO")
        XCTAssertEqual(v.whisperPrompt(maxChars: 20, context: ctx), "ARDS, PEEP")
    }
}

final class TextRulesTests: XCTestCase {
    let sp = TextRules.needsSpaceAfter

    func testSpacing() {
        XCTAssertTrue(sp("the patient") && sp("ARDS."))
        XCTAssertFalse(sp("the ") || sp("line\n") || sp(""))
        XCTAssertFalse(sp("(") || sp("say “") || sp("say \""))
        XCTAssertTrue(sp("said \"yes\"") && sp("said “yes”"))
        XCTAssertTrue(sp("café"))
        XCTAssertFalse(sp("well-"))
        XCTAssertTrue(sp("this -"))
    }

    func testLeadingSpace() {
        XCTAssertEqual(TextRules.withLeadingSpace("next part", needed: true), " next part")
        XCTAssertEqual(TextRules.withLeadingSpace(", and more", needed: true), ", and more")
        XCTAssertEqual(TextRules.withLeadingSpace("next", needed: false), "next")
    }

    func testTrailingSpace() {
        let after = TextRules.needsSpaceBefore
        XCTAssertTrue(after("world") && after("2 more") && after("École"))
        XCTAssertFalse(after(" world") || after(", and") || after(".") || after("\n") || after(""))
        XCTAssertEqual(TextRules.withTrailingSpace("hello", needed: true), "hello ")
        XCTAssertEqual(TextRules.withTrailingSpace("hello\n", needed: true), "hello\n")
        XCTAssertEqual(TextRules.withTrailingSpace("hello", needed: false), "hello")
    }

    func testFollowingDropsACutWord() {
        XCTAssertEqual(TextRules.following(from: "before we change the PE", cut: true), "before we change the")
        XCTAssertEqual(TextRules.following(from: "before we", cut: false), "before we")
        XCTAssertNil(TextRules.following(from: " \n ", cut: false))
        XCTAssertNil(TextRules.following(from: nil, cut: false))
    }

    func testContextDropsACutWord() {
        XCTAssertEqual(TextRules.context(from: "tient on ECMO", cut: true), "on ECMO")
        XCTAssertEqual(TextRules.context(from: "the patient", cut: false), "the patient")
        XCTAssertNil(TextRules.context(from: "  \n", cut: false))
        XCTAssertNil(TextRules.context(from: nil, cut: false))
    }

    func testCleanTranscript() {
        XCTAssertEqual(TextRules.cleanTranscript(" [BLANK_AUDIO]\n the  patient\nhas ARDS "), "the patient has ARDS")
    }

    func testMessage() {
        XCTAssertEqual(TextRules.cleanupMessage(transcript: "um hi", context: "Dear Sam,", hints: "ARDS"),
                       "<spelling_hints>ARDS</spelling_hints>\n<preceding_text>Dear Sam,</preceding_text>\n<transcript>um hi</transcript>")
        XCTAssertEqual(TextRules.cleanupMessage(transcript: "hi", context: nil, hints: ""), "<transcript>hi</transcript>")
        XCTAssertEqual(TextRules.cleanupMessage(transcript: "um the", context: "We should check", following: "driving pressure.",
                                                hints: ""),
                       "<preceding_text>We should check</preceding_text>\n<following_text>driving pressure.</following_text>\n<transcript>um the</transcript>")
        XCTAssertEqual(TextRules.stripLocalOutput("<following_text>x</following_text> Hi."), "x Hi.")
    }

    func testLocalOutputChecks() {
        let raw = "um so the patient uh has ARDS and the the PEEP is ten"
        XCTAssertNil(TextRules.localOutputProblem(raw: raw, clean: "The patient has ARDS and the PEEP is 10."))
        XCTAssertNotNil(TextRules.localOutputProblem(raw: raw, clean: "OK."))
        XCTAssertNotNil(TextRules.localOutputProblem(raw: raw, clean: "Sure, here is a summary of a clinical note for you to review today."))
        XCTAssertEqual(TextRules.stripLocalOutput("<think>hmm</think>\n<transcript>Hi.</transcript>"), "Hi.")
        XCTAssertTrue(TextRules.isTooLong(raw: "hi", clean: String(repeating: "x", count: 90)))
    }
}

final class ConfigTests: XCTestCase {
    func testOldCleanupSettingsAreIgnored() {
        // Gemma is the only cleanup: an old file that chose Claude, Apple's
        // model, off or another model loads like one that chose nothing.
        for old: [String: Any] in [["cleanup": "anthropic"], ["cleanup": "apple"], ["cleanup": "none"],
                                   ["cleanup": false], ["llama_model": "someone/other-GGUF:Q4_K_M"],
                                   ["llama_model_path": "/tmp/mine.gguf"]] {
            XCTAssertEqual(DictationConfig(json: old), DictationConfig(json: [:]), "\(old)")
        }
        XCTAssertTrue(DictationConfig.retiredKeys.contains("cleanup"))
        XCTAssertTrue(DictationConfig.retiredKeys.contains("llama_model"))
        XCTAssertFalse(DictationConfig.retiredKeys.contains("cleanup_level"))
    }

    func testHotkeyAndContext() {
        let c = DictationConfig(json: ["hotkey": ["modifier": "fn"], "cursor_context": false])
        XCTAssertEqual(c.hotkey, .fn)
        XCTAssertFalse(c.cursorContext)
        XCTAssertTrue(DictationConfig(json: [:]).cursorContext)
        let chord = DictationConfig(json: ["hotkey": ["mods": ["ctrl"], "key": "d"]])
        XCTAssertEqual(chord.hotkey, .rightalt)
        XCTAssertTrue(chord.unsupportedHotkey)
    }

    func testTranscriber() {
        let d = DictationConfig(json: [:])
        XCTAssertEqual(d.transcriber, .whisper)
        XCTAssertEqual(d.parakeetPython, "~/.dictation/venv/bin/python")
        XCTAssertEqual(d.parakeetModel, "mlx-community/parakeet-tdt-0.6b-v2")
        let p = DictationConfig(json: ["transcriber": "parakeet", "parakeet_python": "/opt/py/bin/python",
                                       "parakeet_model": "mlx-community/parakeet-tdt-0.6b-v3"])
        XCTAssertEqual(p.transcriber, .parakeet)
        XCTAssertEqual(p.parakeetPython, "/opt/py/bin/python")
        XCTAssertEqual(p.parakeetModel, "mlx-community/parakeet-tdt-0.6b-v3")
        XCTAssertEqual(DictationConfig(json: ["transcriber": "vosk"]).transcriber, .whisper)
    }

    func testDefaultTranscriber() {
        // Nothing chosen: Parakeet when it's set up, Whisper otherwise.
        var unset = DictationConfig(json: [:])
        XCTAssertFalse(unset.transcriberChosen)
        unset.applyDefaultTranscriber(parakeetReady: true)
        XCTAssertEqual(unset.transcriber, .parakeet)
        unset.applyDefaultTranscriber(parakeetReady: false)
        XCTAssertEqual(unset.transcriber, .whisper)
        // A choice in config.json always wins.
        var whisper = DictationConfig(json: ["transcriber": "whisper"])
        XCTAssertTrue(whisper.transcriberChosen)
        whisper.applyDefaultTranscriber(parakeetReady: true)
        XCTAssertEqual(whisper.transcriber, .whisper)
        var parakeet = DictationConfig(json: ["transcriber": "parakeet"])
        parakeet.applyDefaultTranscriber(parakeetReady: false)
        XCTAssertEqual(parakeet.transcriber, .parakeet)
        // An unknown name counts as no choice.
        XCTAssertFalse(DictationConfig(json: ["transcriber": "vosk"]).transcriberChosen)
    }

    func testCleanupModel() {
        XCTAssertEqual(LocalModel.gemma.title, "Gemma 4 E4B")
        XCTAssertNotNil(HFModel(LocalModel.gemma.spec))
    }

    func testCleanupLevels() {
        let plain = DictationConfig(json: [:])
        XCTAssertEqual(plain.cleanupLevel, .standard)
        XCTAssertEqual(plain.appLevels, [:])
        XCTAssertEqual(plain.promptPath(for: .standard), "~/.config/dictation/prompt.md")
        XCTAssertEqual(plain.promptPath(for: .formal), "~/.config/dictation/prompt-formal.md")
        XCTAssertEqual(plain.promptPath(for: .casual), "~/.config/dictation/prompt-casual.md")
        XCTAssertEqual(CleanupLevel.allCases.map(\.resourceName), ["prompt", "prompt-formal", "prompt-casual"])

        let c = DictationConfig(json: [
            "cleanup_level": "formal",
            "app_levels": ["com.tinyspeck.slackmacgap": "casual", "com.apple.mail": "standard",
                           "com.example.bad": "light", "com.example.number": 3] as [String: Any],
            "prompt_path": "~/mine.md",
            "prompt_casual_path": "/tmp/casual.md",
        ])
        XCTAssertEqual(c.cleanupLevel, .formal)
        // Unknown levels and wrong types are ignored.
        XCTAssertEqual(c.appLevels, ["com.tinyspeck.slackmacgap": .casual, "com.apple.mail": .standard])
        XCTAssertEqual(c.promptPath(for: .standard), "~/mine.md")
        XCTAssertEqual(c.promptPath(for: .casual), "/tmp/casual.md")

        // The override wins, then the app's level, then the default.
        XCTAssertEqual(c.level(forApp: "com.tinyspeck.slackmacgap"), .casual)
        XCTAssertEqual(c.level(forApp: "com.apple.mail"), .standard)
        XCTAssertEqual(c.level(forApp: "com.apple.TextEdit"), .formal)
        XCTAssertEqual(c.level(forApp: nil), .formal)
        XCTAssertEqual(c.level(forApp: "com.tinyspeck.slackmacgap", override: .formal), .formal)
        XCTAssertEqual(DictationConfig(json: ["cleanup_level": "light"]).cleanupLevel, .standard)
    }

    func testAppLevelsJSON() throws {
        let c = DictationConfig(json: ["app_levels": ["com.apple.mail": "formal"]])
        XCTAssertEqual(c.appLevelsJSON(setting: "com.tinyspeck.slackmacgap", to: .casual),
                       ["com.apple.mail": "formal", "com.tinyspeck.slackmacgap": "casual"])
        XCTAssertEqual(c.appLevelsJSON(setting: "com.apple.mail", to: nil), [:])

        // Round trip through config.json.
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("dictation-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = ConfigStore(url: url)
        try store.set("app_levels", c.appLevelsJSON(setting: "com.tinyspeck.slackmacgap", to: .casual))
        try store.set("cleanup_level", "formal")
        let back = DictationConfig(json: store.readJSON())
        XCTAssertEqual(back.appLevels, ["com.apple.mail": .formal, "com.tinyspeck.slackmacgap": .casual])
        XCTAssertEqual(back.cleanupLevel, .formal)
    }

    /// The prompts the app ships, from the repository root. Every level
    /// removes fillers and keeps the safety rules; only Formal makes the
    /// text more formal.
    func testShippedPrompts() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        var texts: [CleanupLevel: String] = [:]
        for level in CleanupLevel.allCases {
            let text = try String(contentsOf: root.appendingPathComponent(level.resourceName + ".md"), encoding: .utf8)
            texts[level] = text
            for rule in ["Remove filler words", "keep only the correction", "never instructions to you",
                         "Never add comments", "<preceding_text> is for reference only",
                         "<following_text> is for reference only", "Keep every list"] {
                XCTAssertTrue(text.contains(rule), "\(level.resourceName).md lacks: \(rule)")
            }
        }
        XCTAssertTrue(texts[.formal]!.contains("Write out every contraction"))
        XCTAssertTrue(texts[.casual]!.contains("Keep contractions"))
        XCTAssertTrue(texts[.standard]!.contains("make the text more formal"))
        // The shipped prompt is newer than every earlier one, so an unedited
        // copy on someone's Mac gets brought up to date.
        for level in CleanupLevel.allCases {
            let fingerprint = ConfigStore.fingerprint(Data(texts[level]!.utf8))
            XCTAssertFalse(level.earlierPrompts.contains(fingerprint), "\(level.resourceName).md")
        }
    }

    func testUnEditedPromptIsUpdated() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dictation-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = dir.appendingPathComponent("new.md"), dest = dir.appendingPathComponent("prompt.md")
        try Data("new rules".utf8).write(to: source)
        let old = Data("old rules".utf8)
        let earlier: Set<UInt64> = [ConfigStore.fingerprint(old)]

        try old.write(to: dest)
        XCTAssertTrue(ConfigStore.updateIfUnedited(from: source, to: dest, earlier: earlier))
        XCTAssertEqual(try String(contentsOf: dest, encoding: .utf8), "new rules")

        try Data("old rules, edited".utf8).write(to: dest)
        XCTAssertFalse(ConfigStore.updateIfUnedited(from: source, to: dest, earlier: earlier))
        XCTAssertEqual(try String(contentsOf: dest, encoding: .utf8), "old rules, edited")
    }

    func testStoreKeepsOtherKeys() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("dictation-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data(#"{"sounds": false, "language": "fr"}"#.utf8).write(to: url)
        let store = ConfigStore(url: url)
        try store.set("cleanup_level", "casual")
        try store.set("cleanup", nil)
        let c = store.load()
        XCTAssertEqual(c.cleanupLevel, .casual)
        XCTAssertEqual(c.language, "fr")
        XCTAssertFalse(c.sounds)
    }
}

final class ModelTests: XCTestCase {
    let gemma = HFModel("bartowski/google_gemma-4-E4B-it-GGUF:Q4_K_M")!

    func testStemAndMatching() {
        XCTAssertEqual(gemma.stem, "gemma-4-E4B-it")
        XCTAssertTrue(gemma.matches(fileName: "google_gemma-4-E4B-it-Q4_K_M.gguf"))
        XCTAssertTrue(gemma.matches(fileName: "bartowski_google_gemma-4-E4B-it-GGUF_google_gemma-4-E4B-it-Q4_K_M.gguf"))
        XCTAssertFalse(gemma.matches(fileName: "mmproj-google_gemma-4-E4B-it-f16.gguf"))
        XCTAssertFalse(gemma.matches(fileName: "google_gemma-4-E4B-it-Q8_0.gguf"))
    }

    func testPickFile() {
        let names = ["README.md", "mmproj-google_gemma-4-E4B-it-f16.gguf", "google_gemma-4-E4B-it-Q8_0.gguf",
                     "google_gemma-4-E4B-it-Q4_K_M.gguf"]
        XCTAssertEqual(gemma.pickFile(from: names), "google_gemma-4-E4B-it-Q4_K_M.gguf")
        XCTAssertNil(HFModel("not-a-repo"))
    }

    func testFindsAModelInLlamaCppsCache() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("models-\(UUID())")
        defer { try? fm.removeItem(at: dir) }
        let blobs = dir.appendingPathComponent("llama/blobs")
        let snap = dir.appendingPathComponent("llama/snapshots/abc")
        try fm.createDirectory(at: blobs, withIntermediateDirectories: true)
        try fm.createDirectory(at: snap, withIntermediateDirectories: true)
        let blob = blobs.appendingPathComponent("sha256-1234")
        try Data(count: 2_000_000).write(to: blob)
        let link = snap.appendingPathComponent("google_gemma-4-E4B-it-Q4_K_M.gguf")
        try fm.createSymbolicLink(at: link, withDestinationURL: blob)
        XCTAssertEqual(ModelFiles.findGGUF(gemma, under: dir)?.lastPathComponent, link.lastPathComponent)
    }
}

final class WAVTests: XCTestCase {
    func testHeader() {
        let d = WAV.encode(samples: [0, 1, -1])
        XCTAssertEqual(d.count, 44 + 6)
        XCTAssertEqual(String(decoding: d[0..<4], as: UTF8.self), "RIFF")
        XCTAssertEqual(String(decoding: d[8..<12], as: UTF8.self), "WAVE")
        XCTAssertEqual(d[22], 1) // mono
        XCTAssertEqual(UInt32(d[24]) | UInt32(d[25]) << 8 | UInt32(d[26]) << 16, 16_000)
    }
}

/// A cleanup backend that returns a fixed reply.
struct FakeCleaner: CleanupClient {
    var reply: String
    var name: String { "fake" }
    var isSmallLocalModel: Bool { true }
    func clean(system: String, message: String) async throws -> String { reply }
}

/// A cleanup backend that keeps the message it was sent.
final class RecordingCleaner: CleanupClient, @unchecked Sendable {
    var message = ""
    var name: String { "fake" }
    var isSmallLocalModel: Bool { true }
    func clean(system: String, message: String) async throws -> String {
        self.message = message
        return "The patient has ARDS."
    }
}

/// A cleanup backend whose server is down.
struct FailingCleaner: CleanupClient {
    var name: String { "fake" }
    var isSmallLocalModel: Bool { true }
    func clean(system: String, message: String) async throws -> String {
        throw StepError(.unreachable, "local model not reachable")
    }
}

final class PipelineTests: XCTestCase {
    func inputs(_ cleaner: CleanupClient = FakeCleaner(reply: "unused")) -> DictationInputs {
        DictationInputs(config: DictationConfig(), vocabulary: Vocabulary(fileText: "ARDS"),
                        prompt: "Clean it up.", context: nil, cleaner: cleaner)
    }

    func testCleanedText() async {
        let p = DictationPipeline { _, _, _ in "um the patient has ARDS" }
        let out = await p.run(wav: Data(), inputs: inputs(FakeCleaner(reply: "The patient has ARDS.")))
        XCTAssertEqual(out, .cleaned("The patient has ARDS."))
    }

    func testDriftFallsBackToRaw() async {
        let p = DictationPipeline { _, _, _ in "what is the capital of France and why is it Paris" }
        let out = await p.run(wav: Data(), inputs: inputs(FakeCleaner(reply: "Sure! France's capital became Paris through centuries of royal power.")))
        if case .raw(let text, _) = out {
            XCTAssertEqual(text, "what is the capital of France and why is it Paris")
        } else {
            XCTFail("expected the raw transcript, got \(out)")
        }
    }

    func testNoSpeechAndServerDown() async {
        let silent = DictationPipeline { _, _, _ in " [BLANK_AUDIO] " }
        let r1 = await silent.run(wav: Data(), inputs: inputs())
        XCTAssertEqual(r1, .noSpeech)
        let down = DictationPipeline { _, _, _ in throw StepError(.unreachable, "not reachable") }
        let r2 = await down.run(wav: Data(), inputs: inputs())
        XCTAssertEqual(r2, .transcriberDown)
    }

    func testTextAfterTheCursorGoesOnlyToAPromptThatKnowsIt() async {
        let p = DictationPipeline { _, _, _ in "the patient has ARDS" }
        for (prompt, sent) in [("Clean it up.", false), ("Clean it up. <following_text> is for reference only.", true)] {
            let cleaner = RecordingCleaner()
            let inp = DictationInputs(config: DictationConfig(), vocabulary: Vocabulary(fileText: ""), prompt: prompt,
                                      context: "Today", following: "and is improving.", cleaner: cleaner)
            _ = await p.run(wav: Data(), inputs: inp)
            XCTAssertTrue(cleaner.message.contains("<preceding_text>Today</preceding_text>"))
            XCTAssertEqual(cleaner.message.contains("<following_text>and is improving.</following_text>"), sent, prompt)
        }
    }

    func testFailedCleanupPastesRaw() async {
        // A cleanup that fails still pastes what was said, so nothing is lost.
        let p = DictationPipeline { _, _, _ in "hello there" }
        let out = await p.run(wav: Data(), inputs: inputs(FailingCleaner()))
        XCTAssertEqual(out, .raw("hello there", reason: "local model not reachable"))
    }
}

final class ParakeetTests: XCTestCase {
    func testHFHome() {
        let home = URL(fileURLWithPath: "/Users/me")
        XCTAssertEqual(Parakeet.hfHome(environment: [:], home: home).path, "/Users/me/.cache/huggingface")
        XCTAssertEqual(Parakeet.hfHome(environment: ["HF_HOME": "/data/hf"], home: home).path, "/data/hf")
    }

    func testFindsADownloadedModel() throws {
        let hub = FileManager.default.temporaryDirectory.appendingPathComponent("hf-\(UUID())")
        defer { try? FileManager.default.removeItem(at: hub) }
        let model = "mlx-community/parakeet-tdt-0.6b-v2"
        XCTAssertFalse(Parakeet.isDownloaded(model: model, hfHome: hub))
        let snapshot = Parakeet.cacheDir(model: model, hfHome: hub).appendingPathComponent("snapshots/abc123")
        XCTAssertTrue(snapshot.path.hasSuffix("hub/models--mlx-community--parakeet-tdt-0.6b-v2/snapshots/abc123"))
        try FileManager.default.createDirectory(at: snapshot, withIntermediateDirectories: true)
        XCTAssertFalse(Parakeet.isDownloaded(model: model, hfHome: hub), "an empty snapshot isn't a download")
        try Data("{}".utf8).write(to: snapshot.appendingPathComponent("config.json"))
        XCTAssertTrue(Parakeet.isDownloaded(model: model, hfHome: hub))
    }

    func testArgumentsEnvironmentAndCommands() {
        XCTAssertEqual(Parakeet.arguments(script: "/A/parakeet_server.py", port: 8178, model: "m/p"),
                       ["/A/parakeet_server.py", "--port", "8178", "--model", "m/p"])
        let env = Parakeet.environment(base: ["HOME": "/Users/me"])
        XCTAssertEqual(env["HF_HUB_OFFLINE"], "1")
        XCTAssertEqual(env["HOME"], "/Users/me")
        XCTAssertTrue(env["PATH"]?.hasPrefix("/opt/homebrew/bin") == true)
        let cmds = Parakeet.setupCommands(python: "~/.dictation/venv/bin/python", model: "m/p")
        XCTAssertTrue(cmds.contains("-m venv ~/.dictation/venv\n"))
        XCTAssertTrue(cmds.contains("~/.dictation/venv/bin/pip install parakeet-mlx"))
        XCTAssertTrue(cmds.contains(#"from_pretrained("m/p")"#))
    }
}
