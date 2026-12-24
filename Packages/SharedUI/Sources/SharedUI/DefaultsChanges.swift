import Combine
import Foundation

/// `UserDefaults.didChangeNotification` for the views, delivered on the main thread. Foundation posts it on the thread
/// that wrote the value, and some values are written off the main thread (the rename of the keys of a vault that takes
/// over a new ID).
///
/// A write on the main thread is passed on at once. Writes on other threads are gathered for a moment and passed on
/// once, so that a rename of many keys does not make a view do its work for each of them.
public final class DefaultsChanges: @unchecked Sendable {
    /// The changes of every `UserDefaults` of the app.
    public static let shared = DefaultsChanges()

    public let publisher: AnyPublisher<Void, Never>

    private let subject = PassthroughSubject<Void, Never>()
    private let lock = NSLock()
    /// Whether a delivery for writes on other threads is already scheduled.
    private var isScheduled = false
    private var observer: NSObjectProtocol?

    /// - Parameter defaults: the only defaults to follow; all of them when `nil`.
    public init(defaults: UserDefaults? = nil) {
        publisher = subject.eraseToAnyPublisher()
        observer = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: defaults, queue: nil
        ) { [weak self] _ in
            self?.changed()
        }
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    private func changed() {
        if Thread.isMainThread {
            subject.send()
            return
        }
        let schedules = lock.withLock {
            defer { isScheduled = true }
            return !isScheduled
        }
        guard schedules else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(100)) { [self] in
            // Cleared first: a write from now on schedules the next delivery.
            lock.withLock { isScheduled = false }
            subject.send()
        }
    }
}
