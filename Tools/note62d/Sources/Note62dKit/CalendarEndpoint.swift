import Foundation
import IndexKit
import MCPKit
import TasksKit
import VaultKit

/// The iCal feeds (docs/13, "iCal export úkolů"): reads the tasks from the index and hands them to
/// `ICalExport` from `TasksKit`, which does all the formatting.
actor CalendarEndpoint {
    struct Rendered: Sendable {
        var data: Data
        var etag: String
        var modified: Date
    }

    private struct CacheKey: Hashable {
        var feed: String
        var variant: ICalVariant
    }

    private let feeds: [CalendarFeed]
    private let index: VaultIndex
    private let vaultID: UUID
    private let timeZone: TimeZone
    private let excluded: [String]
    private let state: ServerState
    private let clock: @Sendable () -> Date
    private let access: NoteAccess
    private struct CacheEntry {
        var stamp: Date
        var visible: Set<String>
        var rendered: Rendered
    }

    private var cache: [CacheKey: CacheEntry] = [:]

    init(
        feeds: [CalendarFeed], index: VaultIndex, vaultID: UUID, timeZone: TimeZone,
        excludedFolders: [String], state: ServerState, access: NoteAccess,
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.access = access
        self.feeds = feeds
        self.index = index
        self.vaultID = vaultID
        self.timeZone = timeZone
        excluded = excludedFolders.map { Self.key(VaultPath.components($0).joined(separator: "/")) }
            .filter { !$0.isEmpty }
        self.state = state
        self.clock = clock
    }

    /// The feed whose secret this is (a feed with the secret in its address; feeds read with Basic never match here).
    /// Every feed is compared, so the time does not tell which one matched.
    func feed(forSecret secret: String) -> CalendarFeed? {
        var found: CalendarFeed?
        for feed in feeds where !feed.basicAuth && feed.matches(secret) { found = feed }
        return found
    }

    /// The feed that is read with Basic authentication and has this name in its address.
    func basicFeed(named name: String) -> CalendarFeed? {
        feeds.first { $0.basicAuth && $0.name == name }
    }

    func render(_ feed: CalendarFeed, variant: ICalVariant) async throws -> Rendered {
        // The stamp of the items is the later of the last change of the index and the start of today: stable
        // while nothing changes, and "today" (done tasks of the last days) moves on at midnight.
        let stamp = max(await state.lastChange, startOfDay(clock()))
        let key = CacheKey(feed: feed.name, variant: variant)
        // What a note may show is decided by the disk, not by the index or the cache: a note that was locked
        // since the index read it (and whose removal the watcher has not reported yet) must not be exported. The
        // check is made for every request, and a cached feed is used only when the same notes are visible.
        let indexed = try await index.allTasks().filter { !isExcluded($0.notePath) }
        var visible: [String: Bool] = [:]
        for path in Set(indexed.map(\.notePath)) { visible[path] = access.canReveal(path) }
        let shown = Set(visible.filter(\.value).keys)
        if let cached = cache[key], cached.stamp == stamp, cached.visible == shown { return cached.rendered }
        let tasks = Self.calendarTasks(indexed).filter { shown.contains($0.entry.notePath) }
        let configuration = ICalConfiguration(
            calendarName: feed.name, vaultID: vaultID, timeZone: timeZone, variant: variant, folder: feed.folder,
            tag: feed.tag, eventMinutes: feed.eventMinutes, alarmMinutesBefore: feed.alarmMinutesBefore,
            includeCompletedDays: feed.completedDays, allDay: feed.allDay,
            tags: feed.tags, excludeTags: feed.excludeTags)
        let data = ICalExport.data(tasks, configuration: configuration, generatedAt: stamp)
        let rendered = Rendered(data: data, etag: "\"\(Self.fingerprint(data))\"", modified: stamp)
        cache[key] = CacheEntry(stamp: stamp, visible: shown, rendered: rendered)
        return rendered
    }

    private func startOfDay(_ date: Date) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar.startOfDay(for: date)
    }

    private func isExcluded(_ path: String) -> Bool {
        let comparable = Self.key(path)
        return excluded.contains { VaultPath.isDescendant(comparable, of: $0) }
    }

    /// The tasks as the feed writes them (#1030): the link names the note by its stable ID, and the identity of the
    /// event is that ID with the identity of the task within the note, so a rename or a move keeps the event.
    ///
    /// - A note without an ID: the task is written without a link and keeps the identity the index gave it. Nothing
    ///   is written into the note.
    /// - Copies of a note share the ID: the first task to take an identity keeps it (the tasks come in the order of
    ///   the paths), a later one with the same identity keeps the one the index gave it, so no event is lost.
    static func calendarTasks(_ tasks: [IndexedTask]) -> [ICalTask] {
        var taken = Set<String>()
        return tasks.map { task in
            var id = task.id
            if let noteID = task.noteStableID, !noteID.isEmpty {
                let derived = NoteLink.encode(noteID) + "/" + task.idInNote
                if taken.insert(derived).inserted { id = derived }
            }
            return ICalTask(
                id: id, noteID: task.noteStableID, entry: TaskEntry(notePath: task.notePath, task: task.task))
        }
    }

    /// Case and Unicode spelling aside, like the exclusions of the MCP tools.
    private static func key(_ path: String) -> String {
        path.precomposedStringWithCanonicalMapping.lowercased().precomposedStringWithCanonicalMapping
    }

    /// FNV-1a over the bytes: an `ETag` needs a cheap fingerprint of the content, not a cryptographic hash.
    static func fingerprint(_ data: Data) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in data {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return String(hash, radix: 16)
    }

    /// True when `If-None-Match` names this `ETag` (or is `*`).
    static func matches(ifNoneMatch header: String, etag: String) -> Bool {
        header.split(separator: ",").contains { candidate in
            var text = candidate.trimmingCharacters(in: .whitespaces)
            if text.hasPrefix("W/") { text.removeFirst(2) }
            return text == "*" || text == etag
        }
    }

    /// An HTTP date (`Last-Modified`), always in English and GMT.
    static func httpDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        return formatter.string(from: date)
    }
}
