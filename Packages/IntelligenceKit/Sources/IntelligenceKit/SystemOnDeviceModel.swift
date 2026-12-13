import Foundation

#if canImport(FoundationModels)
import FoundationModels
#endif

/// The language model of the system: Apple's Foundation Models, on macOS and iOS 26 and newer on a device with Apple
/// Intelligence (docs/17). It needs no key and works offline.
///
/// Where the SDK lacks the framework, or the system is older, `make()` returns a model that says why it is not
/// available, and the app falls back to the provider of the settings.
public enum SystemOnDeviceModel {
    public static func make() -> any OnDeviceModel {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, iOS 26.0, *) {
            return FoundationOnDeviceModel()
        }
        return UnavailableOnDeviceModel(.systemTooOld)
        #else
        return UnavailableOnDeviceModel(.frameworkMissing)
        #endif
    }
}

#if canImport(FoundationModels)
@available(macOS 26.0, iOS 26.0, *)
struct FoundationOnDeviceModel: OnDeviceModel {
    var availability: OnDeviceAvailability {
        switch SystemLanguageModel.default.availability {
        case .available: .available
        case .unavailable(.deviceNotEligible): .unavailable(.deviceNotEligible)
        case .unavailable(.appleIntelligenceNotEnabled): .unavailable(.appleIntelligenceNotEnabled)
        case .unavailable(.modelNotReady): .unavailable(.modelNotReady)
        case .unavailable: .unavailable(.unknown)
        }
    }

    func supports(locale: Locale) -> Bool {
        SystemLanguageModel.default.supportsLocale(locale)
    }

    func respond(instructions: String, prompt: String) -> AsyncThrowingStream<String, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    // A session per request: the conversation is kept by the agent, not by the framework.
                    let session = LanguageModelSession(model: .default, instructions: instructions)
                    for try await snapshot in session.streamResponse(to: prompt) {
                        continuation.yield(snapshot.content)
                    }
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish(throwing: CancellationError())
                } catch {
                    continuation.finish(throwing: Self.map(error))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// The cases of `GenerationError` are deprecated on the newest SDK (replaced by `LanguageModelError`), so the
    /// error is told by its name, which both generations share.
    static func map(_ error: any Error) -> OnDeviceError {
        let name = String(describing: error)
        if name.hasPrefix("exceededContextWindowSize") || name.hasPrefix("contextSizeExceeded") {
            return .contextTooLarge
        }
        if name.hasPrefix("decodingFailure") { return .malformedAnswer }
        if name.hasPrefix("guardrailViolation") || name.hasPrefix("refusal") { return .refused }
        return .failed((error as NSError).localizedDescription)
    }
}
#endif
