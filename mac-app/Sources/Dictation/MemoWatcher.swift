import AppKit
import DictationCore

/// Transcribes voice memos in the background: recordings that sync from
/// the phone into the Voice Memos app, or that you save into a folder. Each
/// one goes through the same local transcription and cleanup as dictation
/// and is saved as a Markdown file. Nothing leaves the Mac.
///
/// Live dictation comes first: a long memo is sent to the servers in short
/// pieces, and no new piece goes out while you're dictating.
@MainActor
final class MemoWatcher {
    enum Status: Equatable {
        case off, watching, needsFullDiskAccess, notSynced, folderMissing, waitingForServer
        case working(title: String, done: Int, total: Int)
        case cantSave(String)
    }

    private struct Job {
        var url: URL
        /// The ledger key: the file name for a watched memo, the full path
        /// for a file you picked.
        var key: String
        var added: Date
        var fromVoiceMemos: Bool
        var watched: Bool
    }

    private enum MemoError: Error, CustomStringConvertible {
        case serverDown, tooLong(Double), cantSave(String)
        var description: String {
            switch self {
            case .serverDown: return "the transcription server isn't running"
            case .tooLong(let s): return "the recording is \(MemoText.duration(s)) long; the limit is 4 h"
            case .cantSave(let why): return "couldn't save the transcript: \(why)"
            }
        }
    }

    private unowned let controller: DictationController
    private(set) var status: Status = .off {
        didSet { if status != oldValue { onChange?() } }
    }
    var onChange: (() -> Void)?

    private let store = MemoLedgerStore()
    private(set) var ledger: MemoLedger?
    private var timer: Timer?
    private var worker: Task<Void, Never>?
    private var picked: [URL] = []

    init(controller: DictationController) { self.controller = controller }

    private var config: DictationConfig { controller.config }
    var isWorking: Bool { worker != nil }

    // MARK: Turning it on and off

    /// Called whenever the settings are read; cheap when nothing changed.
    func configChanged() {
        if config.memosEnabled {
            if ledger == nil { ledger = store.load() ?? freshLedger() }
            if timer == nil {
                timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
                    Task { @MainActor in self?.scan() }
                }
                scan()
            }
        } else {
            timer?.invalidate()
            timer = nil
            if worker == nil { status = .off }
        }
    }

    /// Turning the feature on starts from now, so memos recorded while it
    /// was off aren't all transcribed at once. "Transcribe older memos"
    /// reaches back.
    func didEnable() {
        var l = store.load() ?? MemoLedger(since: Date())
        l.since = Date()
        save(l)
    }

    private func freshLedger() -> MemoLedger {
        let l = MemoLedger(since: Date())
        save(l)
        return l
    }

    private func save(_ l: MemoLedger) {
        ledger = l
        do { try store.save(l) } catch { Log.info("memos: couldn't save \(store.url.path): \(error)") }
    }

    /// Also transcribe memos that arrived in the last `days` days.
    func includeOlder(days: Double) {
        var l = ledger ?? store.load() ?? MemoLedger(since: Date())
        l.since = min(l.since, Date().addingTimeInterval(-days * 86_400))
        save(l)
        scan()
    }

    /// Transcribe files you picked, whether or not watching is on.
    func transcribe(files: [URL]) {
        picked.append(contentsOf: files)
        if ledger == nil { ledger = store.load() ?? freshLedger() }
        scan()
    }

    // MARK: Finding memos

    /// Looks for new memos and starts on them unless already working.
    func scan() {
        guard worker == nil else { return }
        var jobs: [Job] = picked.map {
            Job(url: $0, key: $0.path, added: Date(), fromVoiceMemos: false, watched: false)
        }
        picked = []
        if config.memosEnabled, let ledger {
            switch listFiles() {
            case .failure(let problem):
                status = problem
            case .success(let files):
                status = .watching
                let fromVoiceMemos = config.memosSource == .voiceMemos
                jobs += MemoFiles.pending(files, ledger: ledger, now: Date()).map {
                    Job(url: $0.url, key: $0.key, added: $0.added, fromVoiceMemos: fromVoiceMemos, watched: true)
                }
            }
        } else if jobs.isEmpty {
            status = .off
        }
        guard !jobs.isEmpty else { return }
        worker = Task { [weak self] in
            await self?.run(jobs)
            guard let self else { return }
            self.worker = nil
            if case .working = self.status { self.status = self.config.memosEnabled ? .watching : .off }
            if case .waitingForServer = self.status {} else if !self.picked.isEmpty { self.scan() }
        }
    }

    var watchedFolder: URL {
        config.memosSource == .voiceMemos ? MemoPaths.voiceMemosFolder : Paths.expand(config.memosFolder)
    }

    private enum Listing { case success([MemoFile]), failure(Status) }

    private func listFiles() -> Listing {
        let fm = FileManager.default
        let voice = config.memosSource == .voiceMemos
        let dir = watchedFolder
        // The default inbox in iCloud Drive is made for you, so it shows up
        // in the Files app on the phone.
        let defaultInbox = Paths.expand(DictationConfig().memosFolder)
        if !voice && dir == defaultInbox && !fm.fileExists(atPath: dir.path)
            && fm.fileExists(atPath: dir.deletingLastPathComponent().path) {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: false)
        }
        let keys: [URLResourceKey] = [.creationDateKey, .contentModificationDateKey, .fileSizeKey,
                                      .isRegularFileKey, .isUbiquitousItemKey,
                                      .ubiquitousItemDownloadingStatusKey]
        let urls: [URL]
        do {
            urls = try fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys)
        } catch {
            let ns = error as NSError
            let missing = ns.domain == NSCocoaErrorDomain
                && (ns.code == NSFileReadNoSuchFileError || ns.code == NSFileNoSuchFileError)
            if missing { return .failure(voice ? .notSynced : .folderMissing) }
            // macOS refuses to list the Voice Memos folder without Full
            // Disk Access ("Operation not permitted").
            Log.info("memos: can't list \(dir.path): \(ns.domain) \(ns.code)")
            return .failure(voice ? .needsFullDiskAccess : .folderMissing)
        }
        var out: [MemoFile] = []
        for url in urls {
            let name = url.lastPathComponent
            // An iCloud file not yet on this Mac: ".memo.m4a.icloud" on older
            // systems, or a placeholder that isn't downloaded. Ask for it;
            // the next scan picks it up.
            if name.hasPrefix(".") && name.hasSuffix(".icloud") {
                let real = url.deletingLastPathComponent()
                    .appendingPathComponent(String(name.dropFirst().dropLast(7)))
                if MemoFiles.isAudio(real.lastPathComponent) {
                    try? fm.startDownloadingUbiquitousItem(at: real)
                }
                continue
            }
            guard MemoFiles.isAudio(name), let v = try? url.resourceValues(forKeys: Set(keys)),
                  v.isRegularFile == true else { continue }
            if v.isUbiquitousItem == true, let s = v.ubiquitousItemDownloadingStatus, s != .current {
                try? fm.startDownloadingUbiquitousItem(at: url)
                continue
            }
            let added = max(v.creationDate ?? .distantPast, v.contentModificationDate ?? .distantPast)
            out.append(MemoFile(key: name, url: url, added: added, size: Int64(v.fileSize ?? 0)))
        }
        return .success(out)
    }

    // MARK: Transcribing

    private func run(_ jobs: [Job]) async {
        for job in jobs {
            if job.watched && !config.memosEnabled { continue }
            do {
                try await process(job)
            } catch is CancellationError {
                return
            } catch MemoError.serverDown {
                // Not the memo's fault: try again once the server is back.
                Log.info("memos: waiting for the transcription server")
                status = .waitingForServer
                return
            } catch {
                Log.info("memos: \(job.url.lastPathComponent) failed: \(error)")
                if case .cantSave(let why)? = error as? MemoError { status = .cantSave(why) }
                if var l = ledger {
                    l.failures[job.key, default: 0] += 1
                    save(l)
                }
            }
        }
    }

    private func process(_ job: Job) async throws {
        let cfg = config
        let name = job.url.lastPathComponent
        var title = MemoText.displayTitle((name as NSString).deletingPathExtension)
        var recorded = job.added
        if job.fromVoiceMemos {
            recorded = MemoText.dateFromVoiceMemoName(name) ?? job.added
            let info = await Task.detached(priority: .utility) { VoiceMemosLibrary.info(fileName: name) }.value
            if let t = info?.title { title = t }
            if let d = info?.recorded { recorded = d }
        } else if !job.watched,
                  let v = try? job.url.resourceValues(forKeys: [.creationDateKey]), let d = v.creationDate {
            recorded = d
        }
        status = .working(title: title, done: 0, total: 0)
        let t0 = Date()

        let url = job.url
        let samples = try await Task.detached(priority: .utility) {
            try await AudioDecoder.samples(from: url)
        }.value
        let seconds = WAV.duration(of: samples)
        guard seconds <= 4 * 3600 else { throw MemoError.tooLong(seconds) }
        let ranges = await Task.detached(priority: .utility) { MemoChunker.ranges(samples) }.value

        let vocabText = try? String(contentsOf: Paths.expand(cfg.vocabularyPath), encoding: .utf8)
        let vocabulary = Vocabulary(fileText: vocabText, extra: cfg.vocabulary)
        let prompt = try? String(contentsOf: Paths.expand(cfg.promptPath), encoding: .utf8)
        let cleaner = makeCleaner(cfg)
        let cleanupSteps = cleaner == nil ? 0 : max(ranges.count / 2, 1) // a guess, for the progress
        var whisper = WhisperClient(url: cfg.transcribeURL)
        whisper.timeout = 180

        // 1. Transcribe, piece by piece.
        var parts: [String] = []
        for (n, r) in ranges.enumerated() {
            status = .working(title: title, done: n, total: ranges.count + cleanupSteps)
            if MemoChunker.isSilent(samples[r]) { continue }
            let wav = WAV.encode(samples: Array(samples[r]))
            let sofar = parts.joined(separator: " ")
            let whisperPrompt = vocabulary.whisperPrompt(maxChars: cfg.whisperPromptChars,
                                                         context: sofar.isEmpty ? nil : String(sofar.suffix(300)))
            var text = ""
            for attempt in 1...2 {
                guard try await waitForTurn(llama: false) else { throw MemoError.serverDown }
                status = .working(title: title, done: n, total: ranges.count + cleanupSteps)
                do {
                    text = try await whisper.transcribe(wav: wav, language: cfg.language, prompt: whisperPrompt)
                    break
                } catch let e as StepError where e.kind == .unreachable {
                    // The server went away mid-memo: check once, then wait for it.
                    if attempt == 2 { throw MemoError.serverDown }
                    await controller.servers.refresh()
                }
            }
            let clean = TextRules.cleanTranscript(text)
            if !clean.isEmpty { parts.append(clean) }
        }
        let tTranscribe = Date().timeIntervalSince(t0)
        let raw = parts.joined(separator: " ")
        if raw.isEmpty {
            Log.info(String(format: "memos: no speech in a %@ memo", MemoText.duration(seconds)))
            record(job, title: title, output: nil)
            return
        }

        // 2. Clean up, a few sentences at a time.
        var paragraphs = MemoText.pieces(raw)
        var note: String?
        let t1 = Date()
        if let cleaner, let prompt {
            var out: [String] = []
            var previous: String?
            var fellBack = 0
            var llamaGone = false
            for (n, piece) in paragraphs.enumerated() {
                status = .working(title: title, done: ranges.count + n * cleanupSteps / paragraphs.count,
                                  total: ranges.count + cleanupSteps)
                if !llamaGone {
                    let ready = try await waitForTurn(llama: cfg.memoCleanup == .llama)
                    if !ready { llamaGone = true }
                }
                if llamaGone {
                    out.append(piece)
                    fellBack += 1
                    continue
                }
                let message = TextRules.cleanupMessage(transcript: piece, context: previous,
                                                       hints: vocabulary.hints)
                var cleaned: String?
                do {
                    var c = try await withTimeout(90, what: cleaner.name) {
                        try await cleaner.clean(system: prompt, message: message)
                    }
                    if cleaner.isSmallLocalModel { c = TextRules.stripLocalOutput(c) }
                    let drifted = cleaner.isSmallLocalModel && TextRules.localOutputProblem(raw: piece, clean: c) != nil
                    if !c.isEmpty && !drifted && !TextRules.isTooLong(raw: piece, clean: c) { cleaned = c }
                } catch {
                    Log.info("memos: cleanup failed on a paragraph: \(error)")
                }
                out.append(cleaned ?? piece)
                if cleaned == nil { fellBack += 1 }
                previous = cleaned ?? piece
            }
            paragraphs = out
            if fellBack == out.count {
                note = "Not cleaned up: the cleanup model didn't run, so this is the raw transcript."
            } else if fellBack > 0 {
                note = "\(fellBack) of \(out.count) paragraphs are the raw transcript; the cleanup failed on them."
            }
        } else if cfg.memosCleanup && !cfg.cleanup.isLocal {
            note = "Not cleaned up: memos are never sent to Claude, so this is the raw transcript."
        }

        // 3. Save.
        let output = try write(title: title, recorded: recorded, seconds: seconds,
                               paragraphs: paragraphs, note: note, config: cfg)
        record(job, title: title, output: output.path)
        Log.info(String(format: "memos: %@ memo, %d pieces, transcribe %.1fs, cleanup %.1fs",
                        MemoText.duration(seconds), ranges.count, tTranscribe, Date().timeIntervalSince(t1)))
    }

    private func makeCleaner(_ cfg: DictationConfig) -> CleanupClient? {
        switch cfg.memoCleanup {
        case .llama: return LlamaClient(url: cfg.llamaURL)
        case .apple:
            return AppleCleanup.unavailableReason == nil
                ? AppleCleanup.client(strictGuardrails: cfg.appleGuardrails == "default") : nil
        case .anthropic, .none: return nil
        }
    }

    /// Waits until you're not dictating and the server is up. False if the
    /// server stays down (10 minutes for transcription, 2 for cleanup).
    private func waitForTurn(llama: Bool) async throws -> Bool {
        let start = Date()
        let saved = status
        defer { if status == .waitingForServer { status = saved } }
        var checks = 0
        while true {
            try Task.checkCancellation()
            let servers = controller.servers
            let up = llama ? servers.state(.llama).usable : servers.transcriberUsable
            if up && controller.state == .idle { return true }
            if !up {
                if Date().timeIntervalSince(start) > (llama ? 120 : 600) { return false }
                if !llama { status = .waitingForServer }
                checks += 1
                if checks % 30 == 0 { await servers.refresh() } // it may have been started from Terminal
            }
            try await Task.sleep(nanoseconds: 300_000_000)
        }
    }

    private func write(title: String, recorded: Date, seconds: Double, paragraphs: [String],
                       note: String?, config cfg: DictationConfig) throws -> URL {
        let fm = FileManager.default
        let dir = Paths.expand(cfg.memosOutputDir)
        let url: URL
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            url = MemoText.uniqueURL(in: dir, name: MemoText.fileName(title: title, recorded: recorded))
            try MemoText.markdown(title: title, recorded: recorded, seconds: seconds,
                                  paragraphs: paragraphs, note: note)
                .write(to: url, atomically: true, encoding: .utf8)
        } catch {
            throw MemoError.cantSave("\(dir.path): \(error.localizedDescription)")
        }
        if let path = cfg.memosAppendFile {
            let file = Paths.expand(path)
            let section = MemoText.appendSection(title: title, recorded: recorded, seconds: seconds,
                                                 paragraphs: paragraphs)
            do {
                try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                if !fm.fileExists(atPath: file.path) {
                    try "# Voice memos\n".write(to: file, atomically: true, encoding: .utf8)
                }
                let h = try FileHandle(forWritingTo: file)
                defer { try? h.close() }
                _ = try h.seekToEnd()
                try h.write(contentsOf: Data(section.utf8))
            } catch {
                // The memo's own file is saved; just say the running file wasn't.
                Log.info("memos: couldn't add to \(file.path): \(error.localizedDescription)")
            }
        }
        return url
    }

    private func record(_ job: Job, title: String, output: String?) {
        var l = ledger ?? MemoLedger(since: Date())
        l.done[job.key] = MemoLedger.Entry(at: Date(), title: title, output: output)
        l.failures[job.key] = nil
        save(l)
        onChange?()
    }

    // MARK: Getting the text back

    /// The latest saved transcripts, newest first.
    var recent: [MemoLedger.Entry] { (ledger ?? store.load())?.recent(5) ?? [] }

    /// A saved transcript's text, without its title and date lines.
    func text(of entry: MemoLedger.Entry) -> String? {
        guard let path = entry.output, let md = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }
        return MemoText.body(fromMarkdown: md)
    }

    // MARK: For the menu

    var statusText: String {
        switch status {
        case .off: return "Off"
        case .watching:
            return config.memosSource == .voiceMemos
                ? "Watching Voice Memos" : "Watching \(watchedFolder.lastPathComponent)"
        case .needsFullDiskAccess: return "Needs Full Disk Access to read Voice Memos"
        case .notSynced: return "No Voice Memos on this Mac yet"
        case .folderMissing: return "Can't find \(watchedFolder.lastPathComponent)"
        case .waitingForServer: return "Waiting for the transcription server"
        case .working(let title, let done, let total):
            guard total > 0 else { return "Reading “\(title)”" }
            return "Transcribing “\(title)” (\(min(done * 100 / total, 99))%)"
        case .cantSave: return "Can't save transcripts (see the log)"
        }
    }
}
