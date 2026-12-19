import Foundation

#if canImport(CryptoKit)
import CryptoKit
#endif

/// A short-lived record of the notes the app wrote itself, by the hash of the text that was stored. The file
/// watcher reports a write (sometimes more than once, and a read of the file can be late), and what is reported
/// back is then recognized as the app's own write, not as a change by somebody else.
///
/// A hash is kept for its `lifetime` and is not used up by a lookup: the same write comes back as often as the
/// watcher reports it. The text is compared the way ``NoteText/normalized(_:)`` stores it (line endings, BOM and
/// the final newline do not count), by bytes (so a recomposed character is a different text).
public final class OwnWrites: @unchecked Sendable {
    /// How long a write is remembered.
    public let lifetime: TimeInterval

    private struct Entry {
        let key: String
        let hash: Data
        let time: Date
    }

    private let lock = NSLock()
    private var entries: [Entry] = []
    private let now: @Sendable () -> Date
    private let capacity: Int

    public init(capacity: Int = 256, lifetime: TimeInterval = 30, now: @escaping @Sendable () -> Date = { Date() }) {
        self.capacity = capacity
        self.lifetime = lifetime
        self.now = now
    }

    /// Remembers that the app stored `text` in the note at `path`.
    public func record(_ text: String, at path: String) {
        let entry = Entry(key: VaultPath.normalized(path), hash: Self.hash(of: text, at: path), time: now())
        lock.lock()
        defer { lock.unlock() }
        prune()
        entries.append(entry)
        if entries.count > capacity { entries.removeFirst(entries.count - capacity) }
    }

    /// Whether the app stored `text` in the note at `path` a short while ago.
    public func contains(_ text: String, at path: String) -> Bool {
        let key = VaultPath.normalized(path)
        let hash = Self.hash(of: text, at: path)
        lock.lock()
        defer { lock.unlock() }
        prune()
        return entries.contains { $0.key == key && $0.hash == hash }
    }

    /// The notes the app wrote a short while ago (as `contains` knows them), each once.
    public var recentPaths: [String] {
        lock.lock()
        defer { lock.unlock() }
        prune()
        var seen = Set<String>()
        return entries.map(\.key).filter { seen.insert($0).inserted }
    }

    /// Forgets what was written to the note at `path` (something else changed it since).
    public func forget(_ path: String) {
        let key = VaultPath.normalized(path)
        lock.lock()
        defer { lock.unlock() }
        entries.removeAll { $0.key == key }
    }

    private func prune() {
        let limit = now().addingTimeInterval(-lifetime)
        entries.removeAll { $0.time < limit }
    }

    private static func hash(of text: String, at path: String) -> Data {
        let bytes = Data(NoteText.normalized(text, at: path).utf8)
        #if canImport(CryptoKit)
        return Data(SHA256.hash(data: bytes))
        #else
        return bytes
        #endif
    }
}
