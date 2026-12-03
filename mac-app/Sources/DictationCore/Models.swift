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

    /// The part of the file name to look for:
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

/// The local cleanup models the menu offers, in llama-server's -hf form.
/// Any other llama_model in config.json still works; the menu just doesn't
/// list it.
public struct LocalModel: Equatable {
    public var title: String
    public var spec: String
    public var size: String

    /// Google's Gemma 4 E4B, the default.
    public static let gemma = LocalModel(title: "Gemma 4 E4B",
                                         spec: "bartowski/google_gemma-4-E4B-it-GGUF:Q4_K_M",
                                         size: "about 5.4 GB")
    /// Google's MedGemma 1.5 4B, a Gemma 3 model trained further on medical
    /// text. Only its text side is used here, so no vision projector.
    public static let medgemma = LocalModel(title: "MedGemma 1.5 4B (medical)",
                                            spec: "unsloth/medgemma-1.5-4b-it-GGUF:Q4_K_M",
                                            size: "about 2.5 GB")
    public static let all = [gemma, medgemma]
}

public enum ModelFiles {
    /// Looks under `dir` (following llama.cpp's cache links) for this
    /// model's .gguf, so a model that's already downloaded is reused.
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

/// Parakeet runs as parakeet_server.py (shipped inside the app) under a
/// Python you set up with parakeet-mlx, since bundling Python and MLX would
/// add gigabytes to the app. It speaks whisper-server's API on the same port.
public enum Parakeet {
    /// The commands that install parakeet-mlx and download the model once,
    /// the same ones as the README's.
    public static func setupCommands(python: String, model: String) -> String {
        let venv = python.hasSuffix("/bin/python") ? String(python.dropLast("/bin/python".count)) : "~/.dictation/venv"
        return """
            brew install ffmpeg python@3.12
            /opt/homebrew/bin/python3.12 -m venv \(venv)
            \(venv)/bin/pip install parakeet-mlx
            HF_HUB_DISABLE_TELEMETRY=1 \(python) -c 'from parakeet_mlx import from_pretrained; from_pretrained("\(model)")'
            """
    }

    /// Hugging Face's cache: $HF_HOME, or ~/.cache/huggingface.
    public static func hfHome(environment: [String: String] = ProcessInfo.processInfo.environment,
                              home: URL = Paths.home) -> URL {
        if let h = environment["HF_HOME"], !h.isEmpty { return URL(fileURLWithPath: h) }
        return home.appendingPathComponent(".cache/huggingface")
    }

    /// Where huggingface_hub keeps a downloaded repo:
    /// hub/models--owner--name.
    public static func cacheDir(model: String, hfHome: URL) -> URL {
        hfHome.appendingPathComponent("hub/models--" + model.replacingOccurrences(of: "/", with: "--"))
    }

    /// Has the model been downloaded? Looks for a snapshot with files in it.
    public static func isDownloaded(model: String, hfHome: URL) -> Bool {
        let snapshots = cacheDir(model: model, hfHome: hfHome).appendingPathComponent("snapshots")
        let fm = FileManager.default
        guard let revisions = try? fm.contentsOfDirectory(atPath: snapshots.path) else { return false }
        return revisions.contains { rev in
            !((try? fm.contentsOfDirectory(atPath: snapshots.appendingPathComponent(rev).path)) ?? []).isEmpty
        }
    }

    /// Is Parakeet set up: its Python in place and its model downloaded?
    public static func isReady(python: String, model: String, hfHome: URL = Parakeet.hfHome()) -> Bool {
        FileManager.default.isExecutableFile(atPath: Paths.expand(python).path)
            && isDownloaded(model: model, hfHome: hfHome)
    }

    public static func arguments(script: String, port: Int, model: String) -> [String] {
        [script, "--port", String(port), "--model", model]
    }

    /// Offline once downloaded, no telemetry, and Homebrew on the PATH for
    /// ffmpeg, which parakeet-mlx uses to read audio.
    public static func environment(base: [String: String]) -> [String: String] {
        var env = base
        env["HF_HUB_OFFLINE"] = "1"
        env["HF_HUB_DISABLE_TELEMETRY"] = "1"
        env["PATH"] = "/opt/homebrew/bin:/usr/bin:/bin"
        return env
    }
}
