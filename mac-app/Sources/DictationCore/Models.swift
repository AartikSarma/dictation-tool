import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A model on Hugging Face, written the way llama-server's -hf takes it:
/// "owner/repo:QUANT", e.g. "bartowski/google_gemma-4-E4B-it-GGUF:Q4_K_M".
public struct HFModel: Equatable {
    public var repo: String
    public var quant: String

    public init?(_ spec: String) {
        let parts = spec.split(separator: ":", maxSplits: 1).map(String.init)
        guard let repo = parts.first, repo.contains("/") else { return nil }
        self.repo = repo
        self.quant = parts.count > 1 ? parts[1] : ""
    }

    /// The part of the file name to look for, as install.sh does it:
    /// "bartowski/google_gemma-4-E4B-it-GGUF" gives "gemma-4-E4B-it".
    public var stem: String {
        var s = String(repo.split(separator: "/").last ?? "")
        if s.hasSuffix("-GGUF") { s.removeLast(5) }
        if s.hasPrefix("google_") { s.removeFirst(7) }
        return s
    }

    /// Does this file name look like this model's main .gguf (not the
    /// vision projector)?
    public func matches(fileName: String) -> Bool {
        let name = fileName.lowercased()
        guard name.hasSuffix(".gguf"), !name.contains("mmproj") else { return false }
        guard name.contains(stem.lowercased()) || stem.isEmpty else { return false }
        return quant.isEmpty || name.contains(quant.lowercased())
    }

    /// From Hugging Face's file list, the file to download: the first
    /// matching .gguf, preferring one at the top of the repo.
    public func pickFile(from names: [String]) -> String? {
        let candidates = names.filter { n in
            let base = String(n.split(separator: "/").last ?? "")
            let lower = base.lowercased()
            return lower.hasSuffix(".gguf") && !lower.contains("mmproj")
                && (quant.isEmpty || lower.contains(quant.lowercased()))
        }
        return candidates.first { !$0.contains("/") } ?? candidates.first
    }
}

public enum ModelFiles {
    /// Looks under `dir` (following llama.cpp's cache links) for this
    /// model's .gguf, so a model the Hammerspoon installer already
    /// downloaded is reused.
    public static func findGGUF(_ model: HFModel, under dir: URL) -> URL? {
        guard let walker = FileManager.default.enumerator(
            at: dir, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles])
        else { return nil }
        var found: [URL] = []
        for case let url as URL in walker where model.matches(fileName: url.lastPathComponent) {
            let real = url.resolvingSymlinksInPath()
            let size = (try? real.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            if size > 1_000_000 { found.append(url) } // skip stubs and half-written files
        }
        return found.sorted { $0.path < $1.path }.first
    }

    /// Asks Hugging Face which .gguf file in the repo matches the
    /// quantization and returns its download address.
    public static func resolveDownloadURL(_ model: HFModel) async throws -> (URL, String) {
        guard let api = URL(string: "https://huggingface.co/api/models/\(model.repo)") else {
            throw StepError("bad model name \(model.repo)")
        }
        let (data, response) = try await URLSession.shared.data(from: api)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else { throw StepError("Hugging Face returned HTTP \(code) for \(model.repo)") }
        let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let names = (obj?["siblings"] as? [[String: Any]] ?? []).compactMap { $0["rfilename"] as? String }
        guard let file = model.pickFile(from: names),
              let url = URL(string: "https://huggingface.co/\(model.repo)/resolve/main/\(file)")
        else { throw StepError("no \(model.quant) .gguf file in \(model.repo)") }
        let base = String(file.split(separator: "/").last ?? Substring(file))
        return (url, base)
    }
}
