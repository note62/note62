import Foundation
import LockKit
import VaultKit

/// Which protected journals of a vault are open (ADR 0015, docs/16). The key of the locked notes is one for the whole
/// vault; the gate stands in front of it: a protected journal is readable only while the notes are unlocked and the
/// journal is open. Shared by every window of the vault, and readable from any thread.
///
/// Which folders are protected journals is read from the disk at every question, so a mark that a synchronization
/// brought a moment ago counts. Only paths of protected content are asked about, so this stays rare.
final class JournalGate: @unchecked Sendable {
    private let lock = NSLock()
    /// The open journals, by their compared path.
    private var opened: Set<String> = []
    /// Open journals that close as soon as no window works with the key any more (a rename, a move).
    private var waiting: Set<String> = []

    private static let registryLock = NSLock()
    nonisolated(unsafe) private static var registry: [String: JournalGate] = [:]

    /// The gate of the vault folder `root` (one per standardized path, for the life of the process).
    static func shared(forRoot root: URL) -> JournalGate {
        let key = root.standardizedFileURL.path
        return registryLock.withLock {
            if let gate = registry[key] { return gate }
            let gate = JournalGate()
            registry[key] = gate
            return gate
        }
    }

    func isOpen(_ journal: String) -> Bool { lock.withLock { opened.contains(Self.comparable(journal)) } }

    /// The open journals, by their compared path.
    var openJournals: [String] { lock.withLock { opened.sorted() } }

    func open(_ journals: [String]) {
        let journals = journals.map(Self.comparable)
        lock.withLock {
            opened.formUnion(journals)
            waiting.subtract(journals)
        }
    }

    func close(_ journals: [String]) {
        let journals = journals.map(Self.comparable)
        lock.withLock {
            opened.subtract(journals)
            waiting.subtract(journals)
        }
    }

    /// Remembers that the open journals are to be closed when the work with the key is done.
    func closeLater(_ journals: [String]) { lock.withLock { waiting.formUnion(journals.map(Self.comparable)) } }

    func takeWaiting() -> [String] {
        lock.withLock {
            defer { waiting = [] }
            return waiting.sorted()
        }
    }

    /// An open journal stays open when its folder, or one above it, is renamed or moved.
    func move(_ moves: [(from: String, to: String)]) {
        lock.withLock {
            for move in moves {
                let (from, to) = (Self.comparable(move.from), Self.comparable(move.to))
                let moved = { (path: String) in Self.isWithin(path, from) ? to + path.dropFirst(from.count) : path }
                opened = Set(opened.map(moved))
                waiting = Set(waiting.map(moved))
            }
        }
    }

    // MARK: - Paths

    static func comparable(_ path: String) -> String {
        VaultPath.components(path).map(VaultPath.folded).joined(separator: "/")
    }

    /// Both are compared paths. By Unicode scalars, like VaultKit splits paths.
    static func isWithin(_ path: String, _ folder: String) -> Bool {
        path.unicodeScalars.elementsEqual(folder.unicodeScalars)
            || path.unicodeScalars.starts(with: (folder + "/").unicodeScalars)
    }
}

extension Vault {
    var journalGate: JournalGate { JournalGate.shared(forRoot: rootURL) }

    /// The journals whose folder is protected. When a mark of a journal cannot be read or understood, it is not known
    /// which folder it names, so every protected folder counts as one: it asks once more, and nothing is shown by
    /// mistake.
    func protectedJournals() -> [String] {
        let folders = LockedFolderStorage(vaultRoot: rootURL).paths()
        guard !folders.isEmpty else { return [] }
        let marks = JournalStore(vault: self).marks()
        let journals = marks.journals.map(\.path).filter { LockedFolderStorage.isLocked(folder: $0, among: folders) }
        return marks.isDamaged ? journals + folders : journals
    }

    /// The protected journals that `path` is or lies in.
    func protectedJournals(containing path: String) -> [String] {
        let path = JournalGate.comparable(path)
        return protectedJournals().filter { JournalGate.isWithin(path, JournalGate.comparable($0)) }
    }

    /// The protected journals that are closed, by their compared path.
    func closedJournals() -> Set<String> {
        Set(protectedJournals().filter { !journalGate.isOpen($0) }.map(JournalGate.comparable))
    }

    /// Whether `path` lies in a protected journal that is closed: its content is not shown, whatever the state of the
    /// other locked notes.
    func isInClosedJournal(_ path: String) -> Bool {
        protectedJournals(containing: path).contains { !journalGate.isOpen($0) }
    }

    /// The same for many paths; the marks are read once.
    func isAnyInClosedJournal(_ paths: [String]) -> Bool {
        let closed = closedJournals()
        guard !closed.isEmpty else { return false }
        return paths.map(JournalGate.comparable).contains { path in
            closed.contains { JournalGate.isWithin(path, $0) }
        }
    }

    /// The protected journals that `path` lies in, is, or holds.
    func protectedJournals(touching path: String) -> [String] {
        let path = JournalGate.comparable(path)
        return protectedJournals().filter {
            let journal = JournalGate.comparable($0)
            return JournalGate.isWithin(path, journal) || JournalGate.isWithin(journal, path)
        }
    }

    /// Whether `path` lies in a closed journal or is a folder that holds one.
    func touchesClosedJournal(_ path: String) -> Bool {
        protectedJournals(touching: path).contains { !journalGate.isOpen($0) }
    }
}
