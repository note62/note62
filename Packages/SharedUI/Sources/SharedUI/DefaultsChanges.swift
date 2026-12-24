import Combine
import Foundation

/// `UserDefaults.didChangeNotification` for the views.
public final class DefaultsChanges: @unchecked Sendable {
    public let publisher: AnyPublisher<Void, Never>

    public init(defaults: UserDefaults? = nil) {
        publisher = NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification, object: defaults)
            .map { _ in () }
            .eraseToAnyPublisher()
    }
}
