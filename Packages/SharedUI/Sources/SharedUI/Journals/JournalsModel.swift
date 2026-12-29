import Observation
import VaultKit

/// The list of journals (ADR 0015). It is read from the marks; the entries of a journal are looked at only when its
/// row or the journal itself is shown, and nothing is kept on the disk.
@MainActor
@Observable
public final class JournalsModel {
    /// `nil` before the first ``refresh()``.
    public private(set) var list: JournalList?
    /// How many entries the journals have, for those that were asked for.
    public private(set) var entryCounts: [Journal.ID: Int] = [:]

    /// Counts the changes of the marks that ``follow(interval:)`` has seen.
    public private(set) var marksRevision = 0

    @ObservationIgnored private weak var session: VaultSession?
    @ObservationIgnored private var generation = 0

    public init(session: VaultSession) {
        self.session = session
    }

    public var journals: [Journal] { list?.journals ?? [] }

    /// Reads the marks again: when the list shows, and when the tree of the vault or the protected folders change.
    public func refresh() async {
        guard let session else { return }
        generation += 1
        let mine = generation
        let read = await session.journalList()
        // A later call has read newer marks.
        guard mine == generation else { return }
        if read != list { list = read }
        let known = Set(read.journals.map(\.id))
        if !entryCounts.keys.allSatisfy(known.contains) { entryCounts = entryCounts.filter { known.contains($0.key) } }
    }

    /// Keeps the list as the disk has it (a synchronization, an agent, another program), until the task is cancelled; for
    /// as long as the list or a journal is shown. The vault watcher never reports `.note62/`, and an empty folder that
    /// goes changes nothing in the index, so the few marks and their folders are looked at again at an interval.
    public func follow(interval: Duration = .seconds(2)) async {
        guard let vault = session?.vault else { return }
        var last: JournalMarks?
        while !Task.isCancelled {
            let marks = await Task.detached(priority: .utility) { JournalStore(vault: vault).marks() }.value
            if let last, marks != last { marksRevision += 1 }
            last = marks
            await refresh()
            try? await Task.sleep(for: interval)
        }
    }

    /// Counts the entries of a journal by the names of its files; for the row that is on screen, and again when
    /// the tree of the vault changes.
    public func loadEntryCount(of journal: Journal) async {
        guard let entries = try? await session?.journalEntries(of: journal.path) else { return }
        // The journal may have gone while its folder was listed.
        guard journals.contains(where: { $0.id == journal.id }) else { return }
        if entryCounts[journal.id] != entries.count { entryCounts[journal.id] = entries.count }
    }
}
