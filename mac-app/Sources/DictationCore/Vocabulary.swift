import Foundation

/// The word list in vocabulary.txt: one term per line, # for comments, and
/// "heard -> written" for a word Whisper often gets wrong. Same rules as
/// dictate.sh.
public struct Vocabulary: Equatable {
    /// Every term, in file order, without repeats.
    public private(set) var terms: [String] = []
    /// One sentence per "heard -> written" line, for the cleanup model.
    public private(set) var fixes: [String] = []

    public init(fileText: String?, extra: String = "") {
        for line in (fileText ?? "").components(separatedBy: "\n") { read(line) }
        // An older comma-separated "vocabulary" string in config.json still
        // counts, after the file.
        for item in extra.components(separatedBy: ",") { read(item) }
    }

    private mutating func add(_ term: String) {
        guard !term.isEmpty, !terms.contains(term) else { return }
        terms.append(term)
    }

    private mutating func read(_ rawLine: String) {
        let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        if line.isEmpty || line.hasPrefix("#") { return }
        if let arrow = line.range(of: "->") {
            let heard = line[..<arrow.lowerBound].trimmingCharacters(in: .whitespaces)
            let written = line[arrow.upperBound...].trimmingCharacters(in: .whitespaces)
            if !heard.isEmpty && !written.isEmpty {
                fixes.append("\(written) is often misheard as \"\(heard)\"; write \(written) when context fits.")
                add(written)
            }
            return
        }
        add(line)
    }

    /// The prompt for Whisper: terms in file order up to maxChars (cut
    /// between terms), since whisper.cpp keeps only the last 224 tokens of a
    /// prompt. Whatever room is left, up to 200 characters, goes to the end
    /// of the text before the cursor, starting at a word.
    public func whisperPrompt(maxChars: Int, context: String?) -> String {
        var prompt = ""
        for term in terms {
            let next = prompt.isEmpty ? term : prompt + ", " + term
            if next.count > maxChars { break }
            prompt = next
        }
        guard let context, !context.isEmpty else { return prompt }
        let room = min(maxChars - prompt.count - 1, 200)
        guard room >= 20 else { return prompt }
        var tail = context.replacingOccurrences(of: "\n", with: " ")
        if tail.count > room {
            tail = String(tail.suffix(room))
            if let space = tail.firstIndex(of: " ") { tail = String(tail[tail.index(after: space)...]) }
        }
        tail = tail.trimmingCharacters(in: .whitespacesAndNewlines)
        if tail.isEmpty { return prompt }
        return prompt.isEmpty ? tail : prompt + " " + tail
    }

    /// The spelling hints for the cleanup model: every term, then the fixes.
    public var hints: String {
        let list = terms.joined(separator: ", ")
        let fixText = fixes.joined(separator: "\n")
        if fixText.isEmpty { return list }
        return list.isEmpty ? fixText : list + "\n" + fixText
    }
}
