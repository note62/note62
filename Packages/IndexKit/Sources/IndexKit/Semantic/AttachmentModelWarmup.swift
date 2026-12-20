import Foundation

/// Asks an extractor to load its models (``AttachmentTextExtractor/prepare()``) once for the life of the object, on
/// a thread of its own. The first recognition after a clean install, a cleaned cache or an update of the system
/// waits minutes while macOS compiles the model for the Neural Engine (#907); the app starts it when a vault opens,
/// so the files do not wait for it. ``shared`` is the one of the process: the model is prepared once per launch.
public final class AttachmentModelWarmup: @unchecked Sendable {
    public enum State: Sendable, Equatable {
        case idle
        /// The extractor loads its models.
        case running
        case done
    }

    public static let shared = AttachmentModelWarmup()

    private let lock = NSLock()
    private var state = State.idle
    private var waiting: [@Sendable () -> Void] = []

    public init() {}

    public var current: State { lock.withLock { state } }

    /// Starts the preparation unless it ran or runs already. `done` is called on the thread of the preparation when
    /// it ends (at once, on the calling thread, when it had ended before).
    ///
    /// - Returns: true when this call started it.
    @discardableResult
    public func start(
        _ extractor: any AttachmentTextExtractor, qos: QualityOfService = .utility,
        done: @escaping @Sendable () -> Void = {}
    ) -> Bool {
        let (started, finished) = lock.withLock { () -> (Bool, Bool) in
            switch state {
            case .done: return (false, true)
            case .running:
                waiting.append(done)
                return (false, false)
            case .idle:
                state = .running
                waiting.append(done)
                return (true, false)
            }
        }
        if finished { done() }
        guard started else { return false }
        let thread = Thread { [self] in
            extractor.prepare()
            let callbacks = lock.withLock { () -> [@Sendable () -> Void] in
                state = .done
                defer { waiting = [] }
                return waiting
            }
            callbacks.forEach { $0() }
        }
        thread.name = "note62.index.extraction.prepare"
        thread.qualityOfService = qos
        thread.start()
        return true
    }
}
