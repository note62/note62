import EditorKit
import Foundation

/// Who an asynchronous job that opens a note works for. The phone has tabs that share one open note: a job that
/// was started in a tab (a new note, today's note, a search result) must not replace the note of the tab that is on
/// screen when it is done. The job runs inside ``run(_:_:)``; ``VaultSession/open(_:line:inNewTab:)`` asks the
/// owner, and when the tab of the job is not the one on screen the note is only handed to ``park`` (the tab
/// remembers it and shows it when it is chosen again).
///
/// The closures are used on the main actor only.
public struct OpenOwner: @unchecked Sendable {
    /// Whether the tab of the job is on screen now.
    public let isActive: @MainActor () -> Bool
    /// Remembers the note (and the line) that the tab would have shown.
    public let park: @MainActor (_ path: String, _ line: NoteLine?) -> Void

    public init(
        isActive: @escaping @MainActor () -> Bool,
        park: @escaping @MainActor (_ path: String, _ line: NoteLine?) -> Void
    ) {
        self.isActive = isActive
        self.park = park
    }

    @TaskLocal public static var current: OpenOwner?

    /// Runs `body`; every note that it opens belongs to `owner` (nil: to nobody, the note is opened at once).
    @MainActor
    public static func run<T>(_ owner: OpenOwner?, _ body: @MainActor () async -> T) async -> T {
        await $current.withValue(owner) { await body() }
    }
}
