import Foundation
import Observation
import VaultKit

/// The items of the menu of the app icon on the Home Screen (docs/09).
public enum HomeScreenAction: String, CaseIterable, Sendable {
    case scanDocument
    case newNote
    case newTask
    case today

    private static let prefix = "com.note62.app.action."

    /// The type of the shortcut item of the system.
    public var type: String { Self.prefix + rawValue }

    public init?(type: String) {
        guard type.hasPrefix(Self.prefix) else { return nil }
        self.init(rawValue: String(type.dropFirst(Self.prefix.count)))
    }

    /// The link that starts the item from outside (docs/10). A link may come from any web page, so only the items
    /// that open a screen and write nothing by themselves have one.
    public var link: String? {
        switch self {
        case .scanDocument: "\(NoteLink.scheme)://scan"
        case .newTask: "\(NoteLink.scheme)://new-task"
        case .newNote, .today: nil
        }
    }

    /// The item of a link; `nil` for anything but the link itself (a trailing slash aside). Nothing is read from a
    /// link: one with a path, a query or anything else is not one of these.
    public init?(link url: URL) {
        var text = url.absoluteString.lowercased()
        if text.hasSuffix("/") { text.removeLast() }
        guard let action = Self.allCases.first(where: { $0.link == text }) else { return nil }
        self = action
    }

    /// What the menu offers, in its order: the scan only on a device that can scan, Today only with the daily notes on.
    public static func offered(canScan: Bool, dailyNotes: Bool) -> [HomeScreenAction] {
        allCases.filter { action in
            switch action {
            case .scanDocument: canScan
            case .today: dailyNotes
            case .newNote, .newTask: true
            }
        }
    }
}

/// An item of the menu that was chosen and waits for the window it belongs to: first for the window to take it, then,
/// but for the scan, for its vault to be ready.
@MainActor
@Observable
public final class HomeScreenInbox {
    public static let shared = HomeScreenInbox()

    private struct Request {
        let action: HomeScreenAction
        let window: String
        var isReady = false
    }

    private var request: Request?

    public init() {}

    /// The system delivered `action` to the window (the identifier of its scene session).
    public func post(_ action: HomeScreenAction, to window: String) {
        request = Request(action: action, window: window)
    }

    /// The action of `window` that waits for the vault to be ready, or `nil`.
    public func waiting(for window: String) -> HomeScreenAction? {
        request.flatMap { $0.window == window && !$0.isReady ? $0.action : nil }
    }

    /// The vault of the window is ready: its view can carry the action out.
    public func makeReady(for window: String) {
        if request?.window == window { request?.isReady = true }
    }

    /// The action of `window` that can be carried out now.
    public func ready(for window: String) -> HomeScreenAction? {
        request.flatMap { $0.window == window && $0.isReady ? $0.action : nil }
    }

    /// The action was carried out or given up.
    public func finish(for window: String) {
        if request?.window == window { request = nil }
    }
}
