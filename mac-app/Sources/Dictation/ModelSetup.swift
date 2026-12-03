import Foundation
import DictationCore

/// Downloads one file with progress, into `dest` (via a .part name).
final class FileDownload: NSObject, URLSessionDownloadDelegate {
    private let source: URL
    private let dest: URL
    private let onProgress: (Int64, Int64) -> Void
    private let onFinish: (Error?) -> Void
    private var session: URLSession?
    private var moveError: Error?

    init(from source: URL, to dest: URL,
         onProgress: @escaping (Int64, Int64) -> Void, onFinish: @escaping (Error?) -> Void) {
        self.source = source
        self.dest = dest
        self.onProgress = onProgress
        self.onFinish = onFinish
    }

    func start() {
        let s = URLSession(configuration: .default, delegate: self, delegateQueue: .main)
        session = s
        s.downloadTask(with: source).resume()
    }

    func cancel() { session?.invalidateAndCancel() }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        onProgress(totalBytesWritten, totalBytesExpectedToWrite)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // The temporary file is deleted when this returns, so move it now.
        let code = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else {
            moveError = StepError("the server returned HTTP \(code)")
            return
        }
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            let part = dest.appendingPathExtension("part")
            try? fm.removeItem(at: part)
            try fm.moveItem(at: location, to: part)
            try? fm.removeItem(at: dest)
            try fm.moveItem(at: part, to: dest)
        } catch {
            moveError = error
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        session.finishTasksAndInvalidate()
        onFinish(error ?? moveError)
    }
}

/// The two models: the Whisper model for transcription and the .gguf for
/// llama-server. Files already in ~/.dictation/models are found and reused.
@MainActor
final class ModelSetup: ObservableObject {
    enum Status: Equatable {
        case present
        case missing
        case downloading(done: Int64, total: Int64)
        case failed(String)
    }

    @Published private(set) var whisper: Status = .missing
    @Published private(set) var llama: Status = .missing
    var config: DictationConfig
    /// Called after a download finishes, to start its server.
    var onDownloaded: ((ServerManager.Kind) -> Void)?
    private weak var servers: ServerManager?
    private var downloads: [ServerManager.Kind: FileDownload] = [:]

    init(config: DictationConfig, servers: ServerManager) {
        self.config = config
        self.servers = servers
        refresh()
    }

    func status(_ kind: ServerManager.Kind) -> Status { kind == .whisper ? whisper : llama }

    private func setStatus(_ kind: ServerManager.Kind, _ s: Status) {
        if kind == .whisper { whisper = s } else { llama = s }
    }

    func refresh() {
        for kind in ServerManager.Kind.allCases where downloads[kind] == nil {
            setStatus(kind, servers?.model(kind) != nil ? .present : .missing)
        }
    }

    var sizeNote: [ServerManager.Kind: String] {
        let llama = config.localModel.map { "\($0.size) for \($0.title)" } ?? "size unknown"
        return [.whisper: "about 1.6 GB", .llama: llama]
    }

    func download(_ kind: ServerManager.Kind) {
        guard downloads[kind] == nil else { return }
        // Parakeet's model comes with its own setup commands, not from here.
        guard !(kind == .whisper && config.transcriber == .parakeet) else { return }
        setStatus(kind, .downloading(done: 0, total: 0))
        Task {
            do {
                let (url, dest) = try await source(kind)
                Log.info("downloading \(url.absoluteString)")
                let d = FileDownload(from: url, to: dest, onProgress: { [weak self] done, total in
                    MainActor.assumeIsolated { self?.setStatus(kind, .downloading(done: done, total: total)) }
                }, onFinish: { [weak self] error in
                    MainActor.assumeIsolated { self?.finished(kind, error) }
                })
                downloads[kind] = d
                d.start()
            } catch {
                setStatus(kind, .failed("\(error)"))
            }
        }
    }

    func cancel(_ kind: ServerManager.Kind) {
        downloads[kind]?.cancel()
        downloads[kind] = nil
        refresh()
    }

    private func finished(_ kind: ServerManager.Kind, _ error: Error?) {
        guard downloads[kind] != nil else { return } // cancelled
        downloads[kind] = nil
        if let error {
            setStatus(kind, .failed(error.localizedDescription))
            Log.info("model download failed: \(error)")
            return
        }
        refresh()
        if status(kind) == .present { onDownloaded?(kind) }
    }

    /// Where to download from, and where to put the file.
    private func source(_ kind: ServerManager.Kind) async throws -> (URL, URL) {
        switch kind {
        case .whisper:
            guard let url = URL(string: config.whisperModelURL) else { throw StepError("bad whisper_model_url") }
            return (url, Paths.expand(config.whisperModelPath))
        case .llama:
            if let path = config.llamaModelPath {
                throw StepError("llama_model_path is set to \(path) but there's no file there")
            }
            guard let hf = HFModel(config.llamaModel) else { throw StepError("bad llama_model in config.json") }
            let (url, name) = try await ModelFiles.resolveDownloadURL(hf)
            return (url, Paths.modelsDir.appendingPathComponent(name))
        }
    }
}
