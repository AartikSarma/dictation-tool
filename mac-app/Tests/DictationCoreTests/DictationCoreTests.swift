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
    func testDefaultsAndOldCleanupValues() {
        XCTAssertEqual(DictationConfig(json: [:]).cleanup, .llama)
        XCTAssertEqual(DictationConfig(json: ["cleanup": true]).cleanup, .anthropic)
        XCTAssertEqual(DictationConfig(json: ["cleanup": false]).cleanup, .none)
        XCTAssertEqual(DictationConfig(json: ["cleanup": "apple"]).cleanup, .apple)
    }

    func testHotkeyAndContext() {
        let c = DictationConfig(json: ["hotkey": ["modifier": "fn"], "cleanup": "anthropic"])
        XCTAssertEqual(c.hotkey, .fn)
        XCTAssertFalse(c.usesCursorContext, "the text before the cursor never goes to Claude")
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

    func testStoreKeepsOtherKeys() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("dictation-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data(#"{"sounds": false, "language": "fr"}"#.utf8).write(to: url)
        let store = ConfigStore(url: url)
        try store.set("cleanup", "none")
        let c = store.load()
        XCTAssertEqual(c.cleanup, .none)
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

final class PipelineTests: XCTestCase {
    func inputs(_ cleaner: CleanupClient?) -> DictationInputs {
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
        let r1 = await silent.run(wav: Data(), inputs: inputs(nil))
        XCTAssertEqual(r1, .noSpeech)
        let down = DictationPipeline { _, _, _ in throw StepError(.unreachable, "not reachable") }
        let r2 = await down.run(wav: Data(), inputs: inputs(nil))
        XCTAssertEqual(r2, .transcriberDown)
    }

    func testNoCleanerPastesRaw() async {
        let p = DictationPipeline { _, _, _ in "hello there" }
        let out = await p.run(wav: Data(), inputs: inputs(nil))
        XCTAssertEqual(out, .raw("hello there", reason: "cleanup is off"))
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

final class MemoTests: XCTestCase {
    let utc = TimeZone(identifier: "UTC")!

    func testConfigReadsMemoSettings() {
        let c = DictationConfig(json: [
            "memos_enabled": true, "memos_source": "folder", "memos_folder": "~/Inbox",
            "memos_output_dir": "~/Notes", "memos_append_file": "~/Notes/all.md", "memos_cleanup": false,
        ])
        XCTAssertTrue(c.memosEnabled)
        XCTAssertEqual(c.memosSource, .folder)
        XCTAssertEqual(c.memosFolder, "~/Inbox")
        XCTAssertEqual(c.memosOutputDir, "~/Notes")
        XCTAssertEqual(c.memosAppendFile, "~/Notes/all.md")
        XCTAssertEqual(c.memoCleanup, .none)
        let d = DictationConfig(json: [:])
        XCTAssertFalse(d.memosEnabled)
        XCTAssertEqual(d.memosSource, .voiceMemos)
        XCTAssertNil(d.memosAppendFile)
        XCTAssertEqual(d.memoCleanup, .llama)
        // Memos never go to Claude.
        XCTAssertEqual(DictationConfig(json: ["cleanup": "anthropic"]).memoCleanup, .none)
        XCTAssertEqual(DictationConfig(json: ["cleanup": "apple"]).memoCleanup, .apple)
    }

    func testAbbreviatePath() {
        XCTAssertEqual(Paths.abbreviate(Paths.home.appendingPathComponent("Documents/x")), "~/Documents/x")
        XCTAssertEqual(Paths.abbreviate(URL(fileURLWithPath: "/tmp/x")), "/tmp/x")
    }

    func testPendingPicksNewSettledAudioOldestFirst() {
        let now = Date(timeIntervalSince1970: 10_000)
        var ledger = MemoLedger(since: Date(timeIntervalSince1970: 5_000))
        ledger.done["done.m4a"] = .init(at: now, title: "t", output: "/x.md")
        ledger.failures["broken.m4a"] = MemoLedger.maxAttempts
        ledger.failures["retry.m4a"] = 1
        func f(_ name: String, _ added: Double, size: Int64 = 100) -> MemoFile {
            MemoFile(key: name, url: URL(fileURLWithPath: "/m/" + name),
                     added: Date(timeIntervalSince1970: added), size: size)
        }
        let files = [
            f("b.qta", 9_000), f("a.m4a", 8_000), f("old.m4a", 4_000), f("done.m4a", 9_000),
            f("broken.m4a", 9_000), f("retry.m4a", 9_500), f("syncing.m4a", 9_995),
            f("empty.m4a", 9_000, size: 0), f("CloudRecordings.db", 9_000), f(".hidden.m4a", 9_000),
        ]
        XCTAssertEqual(MemoFiles.pending(files, ledger: ledger, now: now).map(\.key),
                       ["a.m4a", "b.qta", "retry.m4a"])
    }

    func testLedgerRoundTripsAndListsRecent() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("memos-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        var l = MemoLedger(since: Date(timeIntervalSince1970: 1_000))
        l.done["a"] = .init(at: Date(timeIntervalSince1970: 2_000), title: "A", output: "/a.md")
        l.done["b"] = .init(at: Date(timeIntervalSince1970: 3_000), title: "B", output: "/b.md")
        l.done["silent"] = .init(at: Date(timeIntervalSince1970: 4_000), title: "S", output: nil)
        l.failures["c"] = 2
        let store = MemoLedgerStore(url: url)
        try store.save(l)
        XCTAssertEqual(store.load(), l)
        XCTAssertEqual(l.recent(5).map(\.title), ["B", "A"])
        XCTAssertNil(MemoLedgerStore(url: url.appendingPathExtension("missing")).load())
    }

    func testChunksCutAtTheQuietestSpot() {
        let rate = 100 // 10 samples per tenth of a second keeps the test small
        var s = [Int16](repeating: 1000, count: rate * 70)
        // Quiet at 20 s and 47 s.
        for i in (rate * 20)..<(rate * 20 + 10) { s[i] = 0 }
        for i in (rate * 47)..<(rate * 47 + 30) { s[i] = 0 }
        let r = MemoChunker.ranges(s, sampleRate: rate, minimum: 15, maximum: 30)
        XCTAssertEqual(r.first?.lowerBound, 0)
        XCTAssertEqual(r.last?.upperBound, s.count)
        for (a, b) in zip(r, r.dropFirst()) { XCTAssertEqual(a.upperBound, b.lowerBound) }
        XCTAssertEqual(r.map(\.count).dropLast().allSatisfy { $0 >= rate * 15 && $0 <= rate * 30 }, true)
        XCTAssertEqual(r[0].upperBound, rate * 20 + 5)
        XCTAssertEqual(r[1].upperBound, rate * 47 + 10)
        XCTAssertEqual(MemoChunker.ranges([Int16](repeating: 5, count: rate * 10), sampleRate: rate),
                       [0..<(rate * 10)])
        XCTAssertEqual(MemoChunker.ranges([], sampleRate: rate), [])
    }

    func testSilence() {
        XCTAssertTrue(MemoChunker.isSilent(ArraySlice([Int16](repeating: 20, count: 3200))))
        var loud = [Int16](repeating: 20, count: 3200)
        for i in 1600..<1700 { loud[i] = 8000 }
        XCTAssertFalse(MemoChunker.isSilent(ArraySlice(loud)))
    }

    func testPiecesKeepWholeSentences() {
        let text = "First one. Second one is here! Third? Fourth sentence ends."
        XCTAssertEqual(MemoText.pieces(text, maxChars: 30),
                       ["First one. Second one is here!", "Third? Fourth sentence ends."])
        XCTAssertEqual(MemoText.pieces(text), [text])
        let long = Array(repeating: "word", count: 20).joined(separator: " ")
        let p = MemoText.pieces(long, maxChars: 24)
        XCTAssertTrue(p.allSatisfy { $0.count <= 24 })
        XCTAssertEqual(p.joined(separator: " "), long)
        XCTAssertEqual(MemoText.pieces(""), [])
    }

    func testTitles() {
        XCTAssertEqual(MemoText.displayTitle("Grant ideas"), "Grant ideas")
        XCTAssertEqual(MemoText.displayTitle("New Recording 12"), "Voice memo")
        XCTAssertEqual(MemoText.displayTitle("20261201 153012-ABCD1234"), "Voice memo")
        XCTAssertEqual(MemoText.displayTitle("2026-12-01T15:30:12Z"), "Voice memo")
        XCTAssertEqual(MemoText.displayTitle(nil), "Voice memo")
        XCTAssertEqual(MemoText.displayTitle("  "), "Voice memo")
    }

    func testDateFromVoiceMemoName() {
        let d = MemoText.dateFromVoiceMemoName("20261201 153012-ABCD1234.m4a", timeZone: utc)
        XCTAssertEqual(d, Date(timeIntervalSince1970: 1_796_139_012))
        XCTAssertNil(MemoText.dateFromVoiceMemoName("Grant ideas.m4a", timeZone: utc))
    }

    func testDurations() {
        XCTAssertEqual(MemoText.duration(44.6), "45 s")
        XCTAssertEqual(MemoText.duration(250), "4 min")
        XCTAssertEqual(MemoText.duration(3900), "1 h 5 min")
        XCTAssertEqual(MemoText.duration(7200), "2 h")
    }

    func testFileNamesAndMarkdown() {
        let when = Date(timeIntervalSince1970: 1_796_139_012) // 2026-12-01 15:30:12 UTC
        XCTAssertEqual(MemoText.fileName(title: "Grant ideas: R01/DP2?", recorded: when, timeZone: utc),
                       "2026-12-01 1530 Grant ideas- R01-DP2.md")
        XCTAssertEqual(MemoText.fileName(title: "...", recorded: when, timeZone: utc), "2026-12-01 1530.md")
        let md = MemoText.markdown(title: "Grant ideas", recorded: when, seconds: 250,
                                   paragraphs: ["One.", "Two."], note: "A note.", timeZone: utc)
        XCTAssertTrue(md.hasPrefix("# Grant ideas\n\n_Recorded Tuesday, December 1, 2026 at 3:30"))
        XCTAssertTrue(md.contains("· 4 min_\n\n_A note._\n\nOne.\n\nTwo.\n"))
        XCTAssertEqual(MemoText.body(fromMarkdown: md), "One.\n\nTwo.")
        let section = MemoText.appendSection(title: "Grant ideas", recorded: when, seconds: 250,
                                             paragraphs: ["One."], timeZone: utc)
        XCTAssertTrue(section.hasPrefix("\n## Grant ideas\n\n_Recorded "))
        XCTAssertTrue(section.hasSuffix("_\n\nOne.\n"))
    }

    func testUniqueURL() {
        let dir = URL(fileURLWithPath: "/notes")
        let taken: Set<String> = ["/notes/a.md", "/notes/a 2.md"]
        XCTAssertEqual(MemoText.uniqueURL(in: dir, name: "a.md", exists: { taken.contains($0.path) }).path,
                       "/notes/a 3.md")
        XCTAssertEqual(MemoText.uniqueURL(in: dir, name: "b.md", exists: { taken.contains($0.path) }).path,
                       "/notes/b.md")
    }
}
