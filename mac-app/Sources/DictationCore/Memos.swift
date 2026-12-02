import Foundation

// Voice memos: recordings made on the phone (or anywhere) that the app
// transcribes in the background and saves as text. This file holds the
// parts that need only Foundation: which files to pick up, how to split a
// long recording, how to split the transcript for cleanup, what the saved
// file looks like, and the record of what's been done.

/// Where the app looks for new recordings.
public enum MemoSource: String, CaseIterable {
    /// The Voice Memos app's own folder, synced from the phone by iCloud.
    /// Reading it needs Full Disk Access.
    case voiceMemos = "voice_memos"
    /// A folder you save or share recordings into, such as one in iCloud Drive.
    case folder

    public var title: String {
        switch self {
        case .voiceMemos: return "From the Voice Memos app"
        case .folder: return "From a folder"
        }
    }
}

public enum MemoPaths {
    /// Where Voice Memos keeps its recordings on macOS 14 and later.
    public static var voiceMemosFolder: URL {
        Paths.home.appendingPathComponent(
            "Library/Group Containers/group.com.apple.VoiceMemos.shared/Recordings")
    }
    /// What's been transcribed, so nothing is done twice.
    public static var ledgerFile: URL {
        Paths.home.appendingPathComponent(".dictation/memos.json")
    }
}

/// One recording found in the watched folder.
public struct MemoFile: Equatable {
    /// The file name relative to the watched folder; the ledger's key.
    public var key: String
    public var url: URL
    /// When the file arrived: the later of its creation and modification
    /// dates, so a memo recorded last week that syncs today counts as new.
    public var added: Date
    public var size: Int64

    public init(key: String, url: URL, added: Date, size: Int64) {
        self.key = key
        self.url = url
        self.added = added
        self.size = size
    }
}

public enum MemoFiles {
    /// Audio the app reads with AVFoundation. Voice Memos saves .m4a, and
    /// .qta on recent systems.
    public static let audioExtensions: Set<String> = [
        "m4a", "qta", "mp3", "wav", "aac", "caf", "aif", "aiff", "mp4", "mov", "m4b", "flac",
    ]

    public static func isAudio(_ name: String) -> Bool {
        guard !name.hasPrefix(".") else { return false }
        return audioExtensions.contains((name as NSString).pathExtension.lowercased())
    }

    /// The files still to transcribe, oldest first: audio that arrived
    /// after `ledger.since`, isn't done, hasn't failed too often, and has
    /// sat untouched for `settle` seconds (so it has finished syncing).
    public static func pending(_ files: [MemoFile], ledger: MemoLedger, now: Date,
                               settle: TimeInterval = 20) -> [MemoFile] {
        files.filter { f in
            isAudio(f.url.lastPathComponent)
                && f.size > 0
                && f.added >= ledger.since
                && ledger.done[f.key] == nil
                && (ledger.failures[f.key] ?? 0) < MemoLedger.maxAttempts
                && now.timeIntervalSince(f.added) >= settle
        }
        .sorted { $0.added < $1.added }
    }
}

// MARK: - The record of what's done

/// ~/.dictation/memos.json. Memos that arrived before `since` are left
/// alone, so turning the feature on doesn't transcribe years of old ones.
public struct MemoLedger: Codable, Equatable {
    public struct Entry: Codable, Equatable {
        public var at: Date
        public var title: String
        /// The transcript file, or nil if the memo had no speech.
        public var output: String?

        public init(at: Date, title: String, output: String?) {
            self.at = at
            self.title = title
            self.output = output
        }
    }

    /// Give up on a file after this many failed tries.
    public static let maxAttempts = 3

    public var since: Date
    public var done: [String: Entry] = [:]
    public var failures: [String: Int] = [:]

    public init(since: Date) { self.since = since }

    /// The latest transcripts that were saved, newest first.
    public func recent(_ n: Int) -> [Entry] {
        Array(done.values.filter { $0.output != nil }.sorted { $0.at > $1.at }.prefix(n))
    }
}

public struct MemoLedgerStore {
    public let url: URL

    public init(url: URL = MemoPaths.ledgerFile) { self.url = url }

    public func load() -> MemoLedger? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return try? d.decode(MemoLedger.self, from: data)
    }

    public func save(_ ledger: MemoLedger) throws {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try e.encode(ledger).write(to: url, options: .atomic)
    }
}

// MARK: - Splitting the audio

/// whisper-server does one request at a time, so a long memo is sent in
/// pieces of about half a minute. Live dictation waits at most for the
/// piece in flight, and the app sends no new piece while you dictate.
public enum MemoChunker {
    /// Ranges of samples, each `minimum` to `maximum` seconds long (the
    /// last may be shorter), cut at the quietest tenth of a second in that
    /// window so words aren't split.
    public static func ranges(_ samples: [Int16], sampleRate: Int = WAV.sampleRate,
                              minimum: Double = 15, maximum: Double = 30) -> [Range<Int>] {
        let count = samples.count
        let minLen = Int(minimum * Double(sampleRate))
        let maxLen = Int(maximum * Double(sampleRate))
        let frame = max(sampleRate / 10, 1)
        var out: [Range<Int>] = []
        var start = 0
        while start < count {
            if count - start <= maxLen {
                out.append(start..<count)
                break
            }
            var best = start + maxLen
            var bestEnergy = Double.greatestFiniteMagnitude
            var f = start + minLen
            while f + frame <= start + maxLen {
                let e = meanAbs(samples, f..<(f + frame))
                if e < bestEnergy {
                    bestEnergy = e
                    best = f + frame / 2
                }
                f += frame
            }
            out.append(start..<best)
            start = best
        }
        return out
    }

    /// Is this stretch silence? Whisper tends to invent words for silence,
    /// so silent pieces aren't sent. True when no tenth of a second is
    /// louder than about -46 dBFS.
    public static func isSilent(_ samples: ArraySlice<Int16>, sampleRate: Int = WAV.sampleRate,
                                threshold: Double = 0.005) -> Bool {
        let frame = max(sampleRate / 10, 1)
        var i = samples.startIndex
        while i < samples.endIndex {
            let end = min(i + frame, samples.endIndex)
            var sum = 0.0
            for j in i..<end {
                let v = Double(samples[j]) / 32768
                sum += v * v
            }
            if (sum / Double(end - i)).squareRoot() > threshold { return false }
            i = end
        }
        return true
    }

    private static func meanAbs(_ s: [Int16], _ r: Range<Int>) -> Double {
        var sum = 0
        for i in r { sum += abs(Int(s[i])) }
        return Double(sum) / Double(r.count)
    }
}

// MARK: - The text

public enum MemoText {
    /// The transcript in pieces of whole sentences, each up to `maxChars`,
    /// for the cleanup model (a small model does better with short input,
    /// and live dictation never waits long behind one piece). A sentence
    /// longer than that is cut between words. Each piece becomes a
    /// paragraph in the saved file.
    public static func pieces(_ text: String, maxChars: Int = 600) -> [String] {
        let sentences = text.replacingOccurrences(of: #"([.!?])\s+"#, with: "$1\n",
                                                  options: .regularExpression)
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        var out: [String] = []
        var current = ""
        func push(_ s: String) {
            if current.isEmpty {
                current = s
            } else if current.count + 1 + s.count <= maxChars {
                current += " " + s
            } else {
                out.append(current)
                current = s
            }
        }
        for sentence in sentences {
            if sentence.count <= maxChars {
                push(sentence)
                continue
            }
            var part = ""
            for word in sentence.split(separator: " ") {
                if !part.isEmpty && part.count + 1 + word.count > maxChars {
                    push(part)
                    part = ""
                }
                part = part.isEmpty ? String(word) : part + " " + word
            }
            if !part.isEmpty { push(part) }
        }
        if !current.isEmpty { out.append(current) }
        return out
    }

    /// The title to show: the memo's own name, unless it's one Voice Memos
    /// made up ("New Recording 12") or a bare timestamp.
    public static func displayTitle(_ raw: String?, fallback: String = "Voice memo") -> String {
        let t = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { return fallback }
        if t.range(of: #"^New Recording( \d+)?$"#, options: .regularExpression) != nil { return fallback }
        if t.range(of: #"^\d{8} \d{6}(-[0-9A-Fa-f]+)?$"#, options: .regularExpression) != nil { return fallback }
        if t.range(of: #"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}"#, options: .regularExpression) != nil { return fallback }
        return t
    }

    /// Voice Memos names its files "20261201 153012-ABCD1234.m4a", after
    /// the local time recording started.
    public static func dateFromVoiceMemoName(_ name: String, timeZone: TimeZone = .current) -> Date? {
        let base = (name as NSString).deletingPathExtension
        guard base.range(of: #"^\d{8} \d{6}"#, options: .regularExpression) != nil else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        f.dateFormat = "yyyyMMdd HHmmss"
        return f.date(from: String(base.prefix(15)))
    }

    /// "45 s", "4 min", "1 h 5 min".
    public static func duration(_ seconds: Double) -> String {
        let s = Int(seconds.rounded())
        if s < 60 { return "\(s) s" }
        let m = (s + 30) / 60
        if m < 60 { return "\(m) min" }
        return m % 60 == 0 ? "\(m / 60) h" : "\(m / 60) h \(m % 60) min"
    }

    private static func formatter(_ format: String, _ tz: TimeZone, posix: Bool) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: posix ? "en_US_POSIX" : "en_US")
        f.timeZone = tz
        f.dateFormat = format
        return f
    }

    /// "Tuesday, December 1, 2026 at 3:30 PM · 4 min"
    public static func recordedLine(recorded: Date, seconds: Double, timeZone: TimeZone = .current) -> String {
        let when = formatter("EEEE, MMMM d, yyyy 'at' h:mm a", timeZone, posix: false).string(from: recorded)
        return "Recorded \(when) · \(duration(seconds))"
    }

    /// One Markdown file per memo.
    public static func markdown(title: String, recorded: Date, seconds: Double, paragraphs: [String],
                                note: String? = nil, timeZone: TimeZone = .current) -> String {
        var s = "# \(title)\n\n_\(recordedLine(recorded: recorded, seconds: seconds, timeZone: timeZone))_\n\n"
        if let note { s += "_\(note)_\n\n" }
        s += paragraphs.joined(separator: "\n\n") + "\n"
        return s
    }

    /// A saved file's text without its title and the italic lines under it,
    /// for copying or pasting.
    public static func body(fromMarkdown md: String) -> String {
        var blocks = md.components(separatedBy: "\n\n")
        if blocks.first?.hasPrefix("# ") == true { blocks.removeFirst() }
        while let b = blocks.first?.trimmingCharacters(in: .whitespacesAndNewlines),
              b.count >= 2, b.hasPrefix("_"), b.hasSuffix("_"), !b.contains("\n") {
            blocks.removeFirst()
        }
        return blocks.joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The same memo as a section to add to the end of one running file.
    public static func appendSection(title: String, recorded: Date, seconds: Double, paragraphs: [String],
                                     timeZone: TimeZone = .current) -> String {
        "\n## \(title)\n\n_\(recordedLine(recorded: recorded, seconds: seconds, timeZone: timeZone))_\n\n"
            + paragraphs.joined(separator: "\n\n") + "\n"
    }

    /// "2026-12-01 1530 Grant ideas.md": sorts by date, safe in Finder.
    public static func fileName(title: String, recorded: Date, timeZone: TimeZone = .current) -> String {
        let stamp = formatter("yyyy-MM-dd HHmm", timeZone, posix: true).string(from: recorded)
        var safe = title.replacingOccurrences(of: #"[/\\:*?"<>|\x00-\x1F]"#, with: "-",
                                              options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: " .-"))
        if safe.count > 80 { safe = String(safe.prefix(80)).trimmingCharacters(in: .whitespaces) }
        return safe.isEmpty ? "\(stamp).md" : "\(stamp) \(safe).md"
    }

    /// `name` in `folder`, or "name 2.md", "name 3.md" if that's taken.
    public static func uniqueURL(in folder: URL, name: String,
                                 exists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }) -> URL {
        let first = folder.appendingPathComponent(name)
        if !exists(first) { return first }
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var n = 2
        while true {
            let u = folder.appendingPathComponent("\(base) \(n)").appendingPathExtension(ext)
            if !exists(u) { return u }
            n += 1
        }
    }
}
