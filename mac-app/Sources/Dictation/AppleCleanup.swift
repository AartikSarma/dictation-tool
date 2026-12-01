import Foundation
import DictationCore
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Apple's on-device model through the Foundation Models framework, called
/// in-process (the Hammerspoon version needed a separate helper). Needs
/// macOS 26 on Apple silicon with Apple Intelligence on, and an SDK that has
/// the framework when building. Not yet tested on a real Mac.
enum AppleCleanup {
    /// Why the model can't be used right now, or nil if it can.
    static var unavailableReason: String? {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            switch SystemLanguageModel.default.availability {
            case .available: return nil
            case .unavailable(let reason): return "Apple's model is unavailable: \(reason)"
            }
        }
        return "Apple's model needs macOS 26"
        #else
        return "this build has no Apple model support (built without the macOS 26 SDK)"
        #endif
    }

    static func client(strictGuardrails: Bool) -> CleanupClient? {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) { return AppleModelClient(strictGuardrails: strictGuardrails) }
        #endif
        return nil
    }
}

#if canImport(FoundationModels)
@available(macOS 26.0, *)
struct AppleModelClient: CleanupClient {
    var strictGuardrails: Bool
    var name: String { "Apple on-device" }
    var isSmallLocalModel: Bool { true }

    func clean(system: String, message: String) async throws -> String {
        // Cleaning up dictation is a text transformation, which is what the
        // permissive guardrails are for: the default ones can block clinical
        // or otherwise sensitive words.
        let model = SystemLanguageModel(
            useCase: .general,
            guardrails: strictGuardrails ? .default : .permissiveContentTransformations)
        guard case .available = model.availability else {
            throw StepError("Apple's model is unavailable")
        }
        let session = LanguageModelSession(model: model, tools: [], instructions: system)
        // Temperature 0: the same transcript should give the same cleanup.
        let response = try await session.respond(to: message, options: GenerationOptions(temperature: 0))
        return response.content
    }
}
#endif
