// apple-cleanup: clean up one dictated transcript with Apple's on-device model.
//
//   apple-cleanup --instructions prompt.md [--strict-guardrails] < message > cleaned
//
// Reads the user message (spelling hints plus <transcript>...</transcript>)
// on stdin, uses the instructions file as the session's instructions, and
// prints the model's reply on stdout. Inference runs on this Mac through the
// Foundation Models framework; this program makes no network calls.
//
// Exit codes, which dictate.sh turns into a raw-transcript fallback:
//   0 cleaned text on stdout
//   2 bad arguments or unreadable input
//   3 model unavailable (unsupported Mac, Apple Intelligence off, model
//     still downloading); the reason is on stderr
//   4 generation failed (guardrail, refusal, context too long, rate
//     limited, ...); the error is on stderr
//
// Needs macOS 26 or later on Apple silicon with Apple Intelligence turned on.
// Build:  swiftc -O -parse-as-library apple-cleanup.swift -o ~/.dictation/apple-cleanup

import Foundation
import FoundationModels

func fail(_ code: Int32, _ message: String) -> Never {
    FileHandle.standardError.write(Data("apple-cleanup: \(message)\n".utf8))
    exit(code)
}

@main
struct AppleCleanup {
    static func main() async {
        let start = ContinuousClock.now
        var instructionsPath: String?
        var strict = false
        var args = CommandLine.arguments.dropFirst()
        while let arg = args.popFirst() {
            switch arg {
            case "--instructions": instructionsPath = args.popFirst()
            case "--strict-guardrails": strict = true
            default: fail(2, "unknown argument \(arg)")
            }
        }
        guard let path = instructionsPath,
              let instructions = try? String(contentsOfFile: path, encoding: .utf8)
        else { fail(2, "usage: apple-cleanup --instructions FILE < message") }

        let input = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
        guard !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { fail(2, "empty input") }

        // Cleaning up dictation is a text transformation, which is what the
        // permissive guardrails are for: the default ones can block clinical
        // or otherwise sensitive words in what you dictate.
        let model = SystemLanguageModel(
            useCase: .general,
            guardrails: strict ? .default : .permissiveContentTransformations)

        switch model.availability {
        case .available: break
        case .unavailable(let reason): fail(3, "model unavailable: \(reason)")
        }

        let session = LanguageModelSession(model: model, tools: [], instructions: instructions)
        do {
            // Temperature 0: the same transcript should give the same cleanup.
            let options = GenerationOptions(sampling: nil, temperature: 0)
            let response = try await session.respond(to: input, options: options)
            print(response.content, terminator: "")
            let t = (ContinuousClock.now - start).components
            let elapsed = Double(t.seconds) + Double(t.attoseconds) / 1e18
            FileHandle.standardError.write(Data(String(format: "apple-cleanup: %.2fs\n", elapsed).utf8))
        } catch {
            fail(4, "\(error)")
        }
    }
}
