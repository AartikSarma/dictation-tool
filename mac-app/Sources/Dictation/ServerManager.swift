import Foundation
import DictationCore

/// Runs the transcription server (whisper-server, or Parakeet's
/// parakeet_server.py) and llama-server as child processes, listening on
/// 127.0.0.1 only. The app bundle carries both servers' programs in
/// Contents/Helpers; without them it falls back to Homebrew's copies.
/// Parakeet runs under the Python you installed parakeet-mlx into.
///
/// If something already answers on a server's port (for example a server
/// you started yourself), the app uses it and leaves it alone.
@MainActor
final class ServerManager: ObservableObject {
    /// The two jobs. `.whisper` is the transcription server, whichever
    /// transcriber runs it.
    enum Kind: String, CaseIterable {
        case whisper, llama
        var program: String { self == .whisper ? "whisper-server" : "llama-server" }
        var title: String { self == .whisper ? "Transcription" : "Cleanup model" }
    }

    enum State: Equatable {
        case stopped, starting, running
        /// Another program is serving this port; the app doesn't manage it.
        case external
        case missingModel, missingProgram
        /// Parakeet is chosen but its Python or model isn't set up.
        case parakeetNotSetUp
        case failed(String)

        var usable: Bool { self == .running || self == .external }

        var text: String {
            switch self {
            case .stopped: return "stopped"
            case .starting: return "starting"
            case .running: return "running"
            case .external: return "running (started outside the app)"
            case .missingModel: return "model not downloaded"
            case .missingProgram: return "server program missing"
            case .parakeetNotSetUp: return "Parakeet isn't set up (see Set up…)"
            case .failed(let why): return "failed: \(why)"
            }
        }
    }

    @Published private(set) var states: [Kind: State] = [.whisper: .stopped, .llama: .stopped]
    var config: DictationConfig
    var onChange: (() -> Void)?

    private var processes: [Kind: Process] = [:]
    private var wanted: Set<Kind> = []
    private var restarts: [Kind: Int] = [:]

    init(config: DictationConfig) { self.config = config }

    func state(_ kind: Kind) -> State { states[kind] ?? .stopped }
    var transcriberUsable: Bool { state(.whisper).usable }

    private func set(_ kind: Kind, _ state: State) {
        states[kind] = state
        onChange?()
    }

    // MARK: Where things are

    private var parakeet: Bool { config.transcriber == .parakeet }

    /// The name used for the server's log file and in messages.
    func serverName(_ kind: Kind) -> String {
        kind == .whisper && parakeet ? "parakeet-server" : kind.program
    }

    /// parakeet_server.py inside the app.
    private var parakeetScript: URL? { Bundle.main.url(forResource: "parakeet_server", withExtension: "py") }

    /// Is Parakeet ready to run: its Python, the script and the model?
    var parakeetReady: Bool {
        Parakeet.isReady(python: config.parakeetPython, model: config.parakeetModel)
    }

    private func endpoint(_ kind: Kind) -> (host: String, port: Int) {
        let url = kind == .whisper ? config.transcribeURL : config.llamaURL
        return (url.host ?? "127.0.0.1", url.port ?? (kind == .whisper ? 8178 : 8179))
    }

    private func healthURL(_ kind: Kind) -> URL {
        let (host, port) = endpoint(kind)
        return URL(string: "http://\(host):\(port)" + (kind == .whisper ? "/" : "/health"))!
    }

    func program(_ kind: Kind) -> URL? {
        if kind == .whisper && parakeet {
            let python = Paths.expand(config.parakeetPython)
            return FileManager.default.isExecutableFile(atPath: python.path) && parakeetScript != nil ? python : nil
        }
        let candidates = [
            Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/\(kind.program)"),
            URL(fileURLWithPath: "/opt/homebrew/bin/\(kind.program)"),
        ]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    func model(_ kind: Kind) -> URL? {
        switch kind {
        case .whisper where parakeet:
            let hub = Parakeet.hfHome()
            return Parakeet.isDownloaded(model: config.parakeetModel, hfHome: hub)
                ? Parakeet.cacheDir(model: config.parakeetModel, hfHome: hub) : nil
        case .whisper:
            let url = Paths.expand(config.whisperModelPath)
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            return size > 1_000_000 ? url : nil
        case .llama:
            if let path = config.llamaModelPath {
                let url = Paths.expand(path)
                return FileManager.default.fileExists(atPath: url.path) ? url : nil
            }
            guard let hf = HFModel(config.llamaModel) else { return nil }
            return ModelFiles.findGGUF(hf, under: Paths.modelsDir)
        }
    }

    private func arguments(_ kind: Kind, model: URL) -> [String] {
        let port = String(endpoint(kind).port)
        switch kind {
        case .whisper where parakeet:
            return Parakeet.arguments(script: parakeetScript?.path ?? "", port: endpoint(kind).port,
                                      model: config.parakeetModel)
        case .whisper:
            return ["--model", model.path, "--host", "127.0.0.1", "--port", port,
                    "--language", config.language, "--threads", "4"]
        case .llama:
            return ["-m", model.path, "--host", "127.0.0.1", "--port", port,
                    "--ctx-size", "4096", "--parallel", "1", "--no-webui"]
        }
    }

    // MARK: Starting and stopping

    /// Starts the transcription server, and the cleanup model when the
    /// cleanup uses it.
    func startAll() async {
        await start(.whisper)
        if config.needsLlama { await start(.llama) }
    }

    func start(_ kind: Kind) async {
        wanted.insert(kind)
        if processes[kind]?.isRunning == true { return }
        let health = healthURL(kind)
        if await Health.answers(health, requireOK: false) {
            if adoptOrphan(kind) { set(kind, .running) } else { set(kind, .external) }
            return
        }
        guard config.manageServers else { set(kind, .stopped); return }
        if kind == .whisper && parakeet && !parakeetReady { set(kind, .parakeetNotSetUp); return }
        guard let program = program(kind) else { set(kind, .missingProgram); return }
        guard let model = model(kind) else { set(kind, .missingModel); return }
        let name = serverName(kind)

        let p = Process()
        p.executableURL = program
        p.arguments = arguments(kind, model: model)
        p.qualityOfService = .userInteractive
        if kind == .whisper && parakeet {
            p.environment = Parakeet.environment(base: ProcessInfo.processInfo.environment)
        }
        if let log = logHandle(name) {
            p.standardOutput = log
            p.standardError = log
        }
        p.terminationHandler = { [weak self] proc in
            Task { @MainActor in self?.exited(kind, proc) }
        }
        do {
            try p.run()
        } catch {
            set(kind, .failed("couldn't start \(name)"))
            Log.info("couldn't start \(program.path): \(error)")
            return
        }
        processes[kind] = p
        writePID(kind, p.processIdentifier)
        set(kind, .starting)
        Log.info("started \(name) on port \(endpoint(kind).port)")

        // The model takes a few seconds to load; llama-server says 503 until
        // it's ready, and Parakeet opens its port once the model is loaded.
        for _ in 0..<240 {
            if processes[kind] !== p { return }
            if await Health.answers(health, requireOK: kind == .llama) {
                restarts[kind] = 0
                set(kind, .running)
                return
            }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        set(kind, .failed("didn't answer within 2 minutes"))
    }

    private func exited(_ kind: Kind, _ proc: Process) {
        guard processes[kind] === proc else { return }
        processes[kind] = nil
        removePID(kind)
        guard wanted.contains(kind) else { set(kind, .stopped); return }
        // Like launchd's KeepAlive, but give up after a few quick crashes.
        let n = (restarts[kind] ?? 0) + 1
        restarts[kind] = n
        Log.info("\(serverName(kind)) exited with status \(proc.terminationStatus)")
        if n > 3 {
            set(kind, .failed("keeps stopping; see \(serverName(kind)).log"))
            return
        }
        set(kind, .starting)
        Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            if wanted.contains(kind) { await start(kind) }
        }
    }

    /// Stops the servers the app started, freeing their memory. Servers
    /// started outside the app keep running.
    func stopAll() {
        wanted.removeAll()
        for (kind, p) in processes {
            p.terminate()
            set(kind, .stopped)
        }
        for kind in Kind.allCases where state(kind) != .external && processes[kind] == nil {
            if killAdopted(kind) { set(kind, .stopped) }
        }
    }

    /// Stops the transcription server and starts it again, after switching
    /// between Whisper and Parakeet. One started outside the app is left
    /// alone and stays in use.
    func restartTranscriber() async { await restart(.whisper) }

    /// Stops a server and starts it again with the current settings, for
    /// example after choosing another local cleanup model. One started
    /// outside the app is left alone and stays in use.
    func restart(_ kind: Kind) async {
        restarts[kind] = 0
        wanted.remove(kind)
        if let p = processes[kind] {
            p.terminate()
            // Wait for the port to be free, so the new server can take it.
            for _ in 0..<40 where p.isRunning {
                try? await Task.sleep(nanoseconds: 250_000_000)
            }
            processes[kind] = nil
            removePID(kind)
        } else if state(kind) != .external, killAdopted(kind) {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
        }
        set(kind, .stopped)
        await start(kind)
    }

    func stopForQuit() {
        wanted.removeAll()
        for (kind, p) in processes {
            p.terminate()
            removePID(kind)
        }
        for kind in Kind.allCases { _ = killAdopted(kind) }
    }

    /// Checks the servers again, e.g. after one was started from Terminal.
    func refresh() async {
        for kind in Kind.allCases where processes[kind] == nil {
            let up = await Health.answers(healthURL(kind), requireOK: false)
            if up && !state(kind).usable { set(kind, .external) }
            if !up && state(kind).usable { set(kind, .stopped) }
        }
    }

    var summary: String {
        let w = state(.whisper), l = state(.llama)
        if w.usable && (l.usable || !config.needsLlama) { return "running" }
        if !w.usable && !l.usable { return w == .starting ? "starting" : "stopped" }
        if !w.usable { return "transcription: \(w.text)" }
        return "cleanup model: \(l.text)"
    }

    var anyRunning: Bool { Kind.allCases.contains { state($0).usable || state($0) == .starting } }

    // MARK: Logs and leftover processes

    private func logHandle(_ name: String) -> FileHandle? {
        let fm = FileManager.default
        try? fm.createDirectory(at: Paths.logsDir, withIntermediateDirectories: true)
        let url = Paths.logsDir.appendingPathComponent("\(name).log")
        if !fm.fileExists(atPath: url.path) { fm.createFile(atPath: url.path, contents: nil) }
        let h = try? FileHandle(forWritingTo: url)
        _ = try? h?.seekToEnd()
        return h
    }

    private func pidFile(_ kind: Kind) -> URL {
        Paths.home.appendingPathComponent(".dictation/run/\(kind.program).pid")
    }

    private func writePID(_ kind: Kind, _ pid: Int32) {
        let url = pidFile(kind)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? String(pid).write(to: url, atomically: true, encoding: .utf8)
    }

    private func removePID(_ kind: Kind) { try? FileManager.default.removeItem(at: pidFile(kind)) }

    /// A server this app started before it last quit or crashed, if it's
    /// still running. Checked by name, so a reused process ID isn't touched.
    /// The transcription slot keeps one PID file whether it ran Whisper or
    /// Parakeet (a Python).
    private func orphanPID(_ kind: Kind) -> Int32? {
        guard let text = try? String(contentsOf: pidFile(kind), encoding: .utf8),
              let pid = Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)), pid > 0,
              kill(pid, 0) == 0
        else { return nil }
        let ps = Process()
        ps.executableURL = URL(fileURLWithPath: "/bin/ps")
        ps.arguments = ["-p", String(pid), "-o", "comm="]
        let pipe = Pipe()
        ps.standardOutput = pipe
        ps.standardError = FileHandle.nullDevice
        guard (try? ps.run()) != nil else { return nil }
        ps.waitUntilExit()
        let name = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let comm = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let ours = comm.hasSuffix(kind.program)
            || (kind == .whisper && comm.split(separator: "/").last?.lowercased().hasPrefix("python") == true)
        return ours ? pid : nil
    }

    private var adopted: [Kind: Int32] = [:]

    private func adoptOrphan(_ kind: Kind) -> Bool {
        guard let pid = orphanPID(kind) else { return false }
        adopted[kind] = pid
        return true
    }

    private func killAdopted(_ kind: Kind) -> Bool {
        guard let pid = adopted[kind] ?? orphanPID(kind) else { return false }
        kill(pid, SIGTERM)
        adopted[kind] = nil
        removePID(kind)
        return true
    }
}
