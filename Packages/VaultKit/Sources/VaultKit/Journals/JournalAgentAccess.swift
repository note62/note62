import Foundation

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// The journals that are closed to agents (ADR 0015): the one place every agent surface asks (`AgentNoteAccess`,
/// `NoteAccess`, `ACPViewPolicy`). Closed is every protected journal and every journal whose mark does not say
/// `agents: true`. When a mark cannot be read or understood, it is not known which folder it closes, so the whole vault
/// is closed.
///
/// The marks are read again when they change on the disk, so a switch turned off or a journal protected holds at once,
/// also for an agent that runs. A copy shares what was read.
public struct JournalAgentAccess: Sendable {
    /// What the marks say at one moment.
    public struct Closed: Sendable, Equatable {
        /// The closed journals, by path.
        public var folders: [String]
        /// A mark cannot be read: nothing of the vault is for agents.
        public var isWholeVault: Bool

        /// Whether `path` is closed (compared without case and Unicode spelling).
        public func contains(_ path: String) -> Bool {
            isWholeVault || folders.contains { JournalAgentAccess.isWithin(path, $0) }
        }
    }

    /// What tells one state of a file or folder from another; an agent cannot set the time of the status change back.
    private struct Stamp: Equatable {
        var inode: UInt64
        var size: Int64
        var changed: Double
    }

    private final class Cache: @unchecked Sendable {
        let lock = NSLock()
        var known: (stamps: [String: Stamp?], closed: Closed)?
    }

    public static let unreadableMessage =
        "The journals of this vault cannot be read, so agents have no access now. Tell the owner of the vault."

    private let vault: Vault
    private let cache = Cache()

    public init(vault: Vault) {
        self.vault = vault
    }

    /// The closed journals now.
    public func closed() -> Closed {
        cache.lock.withLock {
            if let known = cache.known, known.stamps.allSatisfy({ stamp($0.key) == $0.value }) { return known.closed }
            // Stamped before the marks are read: a change in between is seen by the next question.
            let stamps = currentStamps()
            let closed = read()
            // Something changed a moment ago may change again within the same tick of its time: not remembered.
            let limit = Date().timeIntervalSince1970 - 2
            cache.known = stamps.values.allSatisfy { ($0?.changed ?? 0) < limit } ? (stamps, closed) : nil
            return closed
        }
    }

    public func isClosed(_ path: String) -> Bool { closed().contains(path) }

    // MARK: - Reading

    private static let marks = Vault.metadataFolderName + "/journals"
    private static let protected = Vault.metadataFolderName + "/locked-folders"

    private func read() -> Closed {
        let marks = JournalStore(vault: vault).marks()
        guard !marks.isDamaged else { return Closed(folders: marks.journals.map(\.path), isWholeVault: true) }
        // Which folders are protected matters only for a journal that would be open.
        let protected = marks.journals.contains(where: \.agents) ? protectedFolders() : []
        let closed = marks.journals.filter { journal in
            guard journal.agents, let protected else { return true }
            return protected.contains { Self.isWithin(journal.path, $0) }
        }
        return Closed(folders: closed.map(\.path), isWholeVault: false)
    }

    /// The folders protected with the password (docs/16), or `nil` when that cannot be told: every journal counts as
    /// protected then.
    private func protectedFolders() -> [String]? {
        struct Mark: Decodable { var path: String }
        let folder = url(Self.protected)
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else {
            return stamp(Self.protected) == nil ? [] : nil
        }
        var paths: [String] = []
        for name in names {
            // A file of iCloud that is not downloaded stands as a hidden placeholder.
            if name.hasPrefix("."), name.hasSuffix(".json.icloud") { return nil }
            guard name.lowercased().hasSuffix(".json"), !name.hasPrefix(".") else { continue }
            guard let data = try? Data(contentsOf: folder.appendingPathComponent(name)),
                let mark = try? JSONDecoder().decode(Mark.self, from: data), !VaultPath.components(mark.path).isEmpty
            else { return nil }
            paths.append(mark.path)
        }
        return paths
    }

    private static func isWithin(_ path: String, _ folder: String) -> Bool {
        let parts = VaultPath.components(path).map(VaultPath.folded)
        let wanted = VaultPath.components(folder).map(VaultPath.folded)
        return !wanted.isEmpty && parts.starts(with: wanted)
    }

    // MARK: - Changes on the disk

    private func url(_ path: String) -> URL { vault.rootURL.appendingPathComponent(path) }

    private func currentStamps() -> [String: Stamp?] {
        var stamps: [String: Stamp?] = [:]
        for folder in [Self.marks, Self.protected] {
            stamps.updateValue(stamp(folder), forKey: folder)
            for name in (try? FileManager.default.contentsOfDirectory(atPath: url(folder).path)) ?? [] {
                stamps.updateValue(stamp(folder + "/" + name), forKey: folder + "/" + name)
            }
        }
        return stamps
    }

    private func stamp(_ path: String) -> Stamp? {
        var info = stat()
        guard lstat(url(path).path, &info) == 0 else { return nil }
        #if canImport(Darwin)
        let time = info.st_ctimespec
        #else
        let time = info.st_ctim
        #endif
        return Stamp(
            inode: UInt64(truncatingIfNeeded: info.st_ino), size: Int64(info.st_size),
            changed: Double(time.tv_sec) + Double(time.tv_nsec) / 1e9)
    }
}
