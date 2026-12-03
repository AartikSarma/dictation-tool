import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Why a step failed, in words fit for the log. Transcripts never go here.
public struct StepError: Error, CustomStringConvertible {
    public enum Kind { case unreachable, timedOut, other }
    public let kind: Kind
    public let description: String
    public init(_ kind: Kind, _ description: String) {
        self.kind = kind
        self.description = description
    }
    public init(_ description: String) { self.init(.other, description) }
}

/// Runs `operation`, giving up after `seconds`.
public func withTimeout<T: Sendable>(_ seconds: Double, what: String,
                                     _ operation: @escaping @Sendable () async throws -> T) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask { try await operation() }
        group.addTask {
            try await Task.sleep(nanoseconds: UInt64(max(seconds, 0.1) * 1_000_000_000))
            throw StepError(.timedOut, "\(what) timed out after \(seconds)s")
        }
        defer { group.cancelAll() }
        guard let first = try await group.next() else { throw StepError("\(what) returned nothing") }
        return first
    }
}

/// Turns a URLSession error into a StepError that says what happened.
func stepError(_ error: Error, what: String, url: URL) -> Error {
    if error is StepError { return error }
    if let e = error as? URLError {
        switch e.code {
        case .cannotConnectToHost, .networkConnectionLost, .cannotFindHost, .notConnectedToInternet:
            return StepError(.unreachable, "\(what) not reachable at \(url.absoluteString)")
        case .timedOut:
            return StepError(.timedOut, "\(what) timed out")
        case .cancelled:
            return StepError(.timedOut, "\(what) was cancelled")
        default: break
        }
    }
    return StepError("\(what) failed: \(error.localizedDescription)")
}

/// A session that never caches and never stores cookies.
let plainSession: URLSession = {
    let c = URLSessionConfiguration.ephemeral
    c.requestCachePolicy = .reloadIgnoringLocalCacheData
    c.urlCache = nil
    return URLSession(configuration: c)
}()

func errorMessage(_ data: Data) -> String {
    let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    return ((obj?["error"] as? [String: Any])?["message"] as? String) ?? ""
}

// MARK: - Transcription

/// Sends a clip to whisper-server's /inference (or the Parakeet server,
/// which takes the same request).
public struct WhisperClient {
    public var url: URL
    public var timeout: Double = 60

    public init(url: URL) { self.url = url }

    /// The multipart body whisper-server expects.
    public static func multipartBody(wav: Data, fields: [(String, String)], boundary: String) -> Data {
        var body = Data()
        func add(_ s: String) { body.append(Data(s.utf8)) }
        for (name, value) in fields {
            add("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n")
        }
        add("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"clip.wav\"\r\n")
        add("Content-Type: audio/wav\r\n\r\n")
        body.append(wav)
        add("\r\n--\(boundary)--\r\n")
        return body
    }

    /// The transcript as whisper-server returned it (not yet cleaned).
    public func transcribe(wav: Data, language: String, prompt: String) async throws -> String {
        let boundary = "dictation-\(UUID().uuidString)"
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.httpMethod = "POST"
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        req.httpBody = Self.multipartBody(wav: wav, fields: [
            ("response_format", "json"), ("temperature", "0"),
            ("language", language), ("prompt", prompt),
        ], boundary: boundary)
        let url = self.url
        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await plainSession.data(for: req)
        } catch {
            throw stepError(error, what: "transcription server", url: url)
        }
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else {
            throw StepError("transcription server returned HTTP \(code) \(errorMessage(data))")
        }
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw StepError("transcription server sent something other than JSON")
        }
        return obj["text"] as? String ?? ""
    }
}

// MARK: - Cleanup

/// One way to clean up a transcript. `system` is the cleanup level's prompt; `message` holds
/// the hints, the text before the cursor and the transcript.
public protocol CleanupClient: Sendable {
    /// A short name for the log, such as "local model".
    var name: String { get }
    /// Small local models get extra drift checks.
    var isSmallLocalModel: Bool { get }
    func clean(system: String, message: String) async throws -> String
}

/// llama.cpp's llama-server, OpenAI-style chat endpoint.
public struct LlamaClient: CleanupClient {
    public var url: URL
    public var name: String { "local model" }
    public var isSmallLocalModel: Bool { true }

    public init(url: URL) { self.url = url }

    /// Temperature 0, so the same transcript gives the same cleanup.
    /// enable_thinking=false matters only for a model that "thinks".
    public static func body(system: String, message: String) -> [String: Any] {
        [
            "messages": [["role": "system", "content": system], ["role": "user", "content": message]],
            "temperature": 0,
            "max_tokens": 2048,
            "cache_prompt": true,
            "chat_template_kwargs": ["enable_thinking": false],
        ]
    }

    public func clean(system: String, message: String) async throws -> String {
        var req = URLRequest(url: url, timeoutInterval: 120)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        req.httpBody = try JSONSerialization.data(withJSONObject: Self.body(system: system, message: message))
        let url = self.url
        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await plainSession.data(for: req)
        } catch {
            throw stepError(error, what: "local model server", url: url)
        }
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else { // 503 while the model is still loading
            throw StepError("local model returned HTTP \(code) \(errorMessage(data))")
        }
        let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        let choice = (obj?["choices"] as? [[String: Any]])?.first
        let finish = choice?["finish_reason"] as? String ?? ""
        guard finish == "stop" else { throw StepError("local model stopped with '\(finish)'") }
        return (choice?["message"] as? [String: Any])?["content"] as? String ?? ""
    }
}

/// Claude through the Messages API. The only backend that leaves the Mac.
public struct AnthropicClient: CleanupClient {
    public var apiKey: String
    public var model: String
    public var effort: String
    public var url = URL(string: "https://api.anthropic.com/v1/messages")!
    public var name: String { model }
    public var isSmallLocalModel: Bool { false }

    public init(apiKey: String, model: String, effort: String) {
        self.apiKey = apiKey
        self.model = model
        self.effort = effort
    }

    /// Thinking adds latency and this task doesn't need it. Haiku 5.5 turns
    /// it off with "disabled"; Sonnet 5.5 rejects that and uses
    /// "between_tools"; Opus and Fable rely on low effort alone.
    public static func body(model: String, effort: String, system: String, message: String) -> [String: Any] {
        var b: [String: Any] = [
            "model": model,
            "max_tokens": 4096,
            "system": system,
            "output_config": ["effort": effort],
            "messages": [["role": "user", "content": message]],
        ]
        if model.hasPrefix("claude-haiku-5") {
            b["thinking"] = ["type": "disabled"]
        } else if model.hasPrefix("claude-sonnet-5-5") {
            b["thinking"] = ["type": "between_tools"]
        }
        return b
    }

    public func clean(system: String, message: String) async throws -> String {
        var req = URLRequest(url: url, timeoutInterval: 60)
        req.httpMethod = "POST"
        req.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        req.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        req.httpBody = try JSONSerialization.data(
            withJSONObject: Self.body(model: model, effort: effort, system: system, message: message))
        let url = self.url
        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await plainSession.data(for: req)
        } catch {
            throw stepError(error, what: "Claude", url: url)
        }
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else { throw StepError("Claude returned HTTP \(code) \(errorMessage(data))") }
        let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        let stop = obj?["stop_reason"] as? String ?? ""
        guard stop == "end_turn" else { throw StepError("Claude stopped with '\(stop)'") }
        let blocks = obj?["content"] as? [[String: Any]] ?? []
        return blocks.filter { $0["type"] as? String == "text" }
            .compactMap { $0["text"] as? String }.joined()
    }
}

// MARK: - Health checks

public enum Health {
    /// Does anything answer HTTP at this address? whisper-server has no
    /// health page, so any response counts; with `requireOK`, it must be 2xx
    /// (llama-server's /health says 503 while the model loads).
    public static func answers(_ url: URL, requireOK: Bool, timeout: Double = 1.5) async -> Bool {
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.httpMethod = "GET"
        guard let (_, response) = try? await plainSession.data(for: req),
              let http = response as? HTTPURLResponse else { return false }
        return !requireOK || (200..<300).contains(http.statusCode)
    }
}
