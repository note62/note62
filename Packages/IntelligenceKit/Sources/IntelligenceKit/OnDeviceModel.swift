import Foundation

/// Why the model of the device cannot be used now (docs/17). The app words each reason in its language.
public enum OnDeviceUnavailableReason: String, Sendable, Hashable, CaseIterable {
    /// The system is older than the one that brings Foundation Models (macOS and iOS 26).
    case systemTooOld
    /// This build has no Foundation Models (built with an older SDK, or a platform without it).
    case frameworkMissing
    /// The device does not support Apple Intelligence.
    case deviceNotEligible
    /// Apple Intelligence is switched off in the system settings.
    case appleIntelligenceNotEnabled
    /// The model is still downloading or being prepared.
    case modelNotReady
    /// The system reported a reason this version does not know.
    case unknown
}

public enum OnDeviceAvailability: Sendable, Hashable {
    case available
    case unavailable(OnDeviceUnavailableReason)

    public var isAvailable: Bool { self == .available }
}

/// The language model of the device, as the rest of the app sees it. The real one is Apple's Foundation Models
/// (``SystemOnDeviceModel``); tests use a fake, so nothing depends on the hardware.
public protocol OnDeviceModel: Sendable {
    var availability: OnDeviceAvailability { get }

    /// The largest text (in characters) a quick action should hand to the model. The context window of the model is
    /// small, and the answer has to fit in it too.
    var maxInputCharacters: Int { get }

    /// Whether the model handles the language (the language of the app, docs/17: Czech is not verified).
    func supports(locale: Locale) -> Bool

    /// Streams the answer. Every element is the whole answer so far (as Foundation Models delivers it), not a piece.
    func respond(instructions: String, prompt: String) -> AsyncThrowingStream<String, any Error>

    /// Guided generation (docs/17): the model fills typed tasks instead of writing text. Returns `nil` when this model
    /// cannot do it, and the caller asks for text and parses it. The tasks are untrusted: the caller checks them.
    func generateTasks(instructions: String, prompt: String) async throws -> [GeneratedTask]?
}

extension OnDeviceModel {
    public var maxInputCharacters: Int { 4000 }
    public func supports(locale: Locale) -> Bool { true }
    public func generateTasks(instructions: String, prompt: String) async throws -> [GeneratedTask]? { nil }
}

/// What a model that cannot run says: the reason and nothing else.
public struct UnavailableOnDeviceModel: OnDeviceModel {
    public let reason: OnDeviceUnavailableReason

    public init(_ reason: OnDeviceUnavailableReason) {
        self.reason = reason
    }

    public var availability: OnDeviceAvailability { .unavailable(reason) }

    public func respond(instructions: String, prompt: String) -> AsyncThrowingStream<String, any Error> {
        AsyncThrowingStream { $0.finish(throwing: OnDeviceError.unavailable(reason)) }
    }
}

public enum OnDeviceError: Error, Equatable, Sendable, CustomStringConvertible {
    case unavailable(OnDeviceUnavailableReason)
    /// The model refused to answer (its guardrails).
    case refused
    /// The text and the answer do not fit in the context window of the model.
    case contextTooLarge
    /// Guided generation returned something that does not fit the typed answer (a decoding error). The caller may ask
    /// for text instead.
    case malformedAnswer
    case failed(String)

    public var description: String {
        switch self {
        case .unavailable(let reason): "The on-device model is not available (\(reason.rawValue))."
        case .refused: "The on-device model did not answer this request."
        case .contextTooLarge: "The text is too long for the on-device model."
        case .malformedAnswer: "The on-device model answered in a form that could not be read."
        case .failed(let message): "The on-device model failed: \(message)"
        }
    }
}
