import Foundation

/// Small text rules shared by the pipeline and the paste, ported from
/// dictate.sh and dictation.lua.
public enum TextRules {
    // MARK: Spacing

    private static let openers: Set<Character> = ["(", "[", "{", "/", "—", "“", "‘", "«", "¿", "¡"]

    /// Does text pasted after `before` need a space first? Not at the start
    /// of a field or line, after a space, or after an opening bracket or quote.
    public static func needsSpaceAfter(_ before: String) -> Bool {
        guard let last = before.last else { return false }
        if last.isWhitespace || openers.contains(last) { return false }
        if last == "\"" || last == "'" || last == "-" {
            // Straight quotes and dashes open when they follow a space
            // (say "|) and close or join otherwise (said "yes"|, well-|).
            let prev = before.dropLast().last
            if last == "-" { return prev?.isWhitespace ?? false }
            guard let prev else { return false }
            return !(prev.isWhitespace || prev == "(" || prev == "[" || prev == "{")
        }
        return true
    }

    /// Adds the leading space when it's needed and the text doesn't start
    /// with whitespace or closing punctuation.
    public static func withLeadingSpace(_ text: String, needed: Bool) -> String {
        guard needed, let first = text.first else { return text }
        if first.isWhitespace || ".,;:!?)]}".contains(first) { return text }
        return " " + text
    }

    // MARK: Text before the cursor

    /// Turns what Accessibility read into context for the models: whole
    /// words only (drop a word cut off at the start), and nothing if it's
    /// all whitespace.
    public static func context(from text: String?, cut: Bool) -> String? {
        guard var text else { return nil }
        if cut, let r = text.range(of: #"^\S*\s+"#, options: .regularExpression) {
            text.removeSubrange(r)
        }
        guard text.contains(where: { !$0.isWhitespace }) else { return nil }
        return text
    }

    // MARK: Transcripts

    /// Keeps Whisper's text, drops markers such as [BLANK_AUDIO] and
    /// collapses whitespace.
    public static func cleanTranscript(_ text: String) -> String {
        var t = text.replacingOccurrences(of: #"\[[A-Z_ ]+\]"#, with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The message every cleanup backend gets: spelling hints, the text
    /// before the cursor, then the transcript.
    public static func cleanupMessage(transcript: String, context: String?, hints: String) -> String {
        var message = "<transcript>\(transcript)</transcript>"
        if let context, !context.isEmpty { message = "<preceding_text>\(context)</preceding_text>\n" + message }
        if !hints.isEmpty { message = "<spelling_hints>\(hints)</spelling_hints>\n" + message }
        return message
    }

    // MARK: Checking the cleanup

    /// Drops any <think> block and echoed tags a small local model adds.
    public static func stripLocalOutput(_ text: String) -> String {
        var t = text.replacingOccurrences(of: #"(?s)<think>.*?</think>"#, with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: #"</?(transcript|spelling_hints|preceding_text)>"#, with: "",
                                   options: .regularExpression)
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func words(_ s: String) -> [String] {
        let lower = s.lowercased()
        guard let re = try? NSRegularExpression(pattern: "[a-z0-9]+") else { return [] }
        let ns = lower as NSString
        return re.matches(in: lower, range: NSRange(location: 0, length: ns.length))
            .map { ns.substring(with: $0.range) }
    }

    /// Why a local model's cleanup can't be trusted, or nil if it looks fine.
    /// A cleanup keeps most of the speaker's words and much of their length;
    /// a model that answered, refused or rewrote the dictation doesn't.
    public static func localOutputProblem(raw: String, clean: String) -> String? {
        if raw.count >= 40 && clean.count * 3 < raw.count {
            return "cleanup was much shorter than the transcript"
        }
        let said = Set(words(raw))
        let out = words(clean)
        if out.count >= 4 && Double(out.filter { said.contains($0) }.count) < Double(out.count) / 2 {
            return "cleanup used mostly words that weren't dictated"
        }
        return nil
    }

    /// Output much longer than the transcript means the model answered or
    /// expanded the text instead of cleaning it. Applies to every backend.
    public static func isTooLong(raw: String, clean: String) -> Bool {
        clean.count > raw.count * 2 + 80
    }
}
