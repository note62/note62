import CoreGraphics
import Foundation
import Observation
import VaultKit

/// The entries of one day.
public struct JournalDay: Identifiable, Equatable, Sendable {
    public let date: JournalDate
    public internal(set) var entries: [JournalEntry]

    public var id: JournalDate { date }
}

/// The timeline of a journal (ADR 0015): its days, "A year ago" above them, and the cards of the entries on the screen.
///
/// The days come from the names of the files alone. An entry is read only while its card is on the screen
/// (``show(_:)``, ``hide(_:)``), into memory, and nothing is written to the disk. Of a protected journal that is closed
/// there is nothing here, not even the days; when it closes everything goes at once, in the same turn.
@MainActor
@Observable
public final class JournalTimelineModel {
    public enum Phase: Equatable, Sendable {
        case loading
        /// The journal is protected and closed: the view offers to unlock it.
        case locked
        case shown
        case failed(JournalError)
    }

    public let journal: String
    public private(set) var phase = Phase.loading
    /// The days with entries, the newest first.
    public private(set) var days: [JournalDay] = []
    /// The entries of the same day and month in earlier years, the latest year first.
    public private(set) var earlierYears: [JournalDay] = []
    /// The cards on the screen by the path of the entry; none while it is read for the first time.
    public private(set) var cards: [String: JournalCardState] = [:]
    /// The day "A year ago" looks back from; the view sets it when the day changes.
    public var today: JournalDate? {
        didSet { if today != oldValue { findEarlierYears() } }
    }

    /// How many pictures of an entry are loaded, and the longer side of each.
    @ObservationIgnored public var pictureLimit = 4
    @ObservationIgnored public var pictureSize = 900

    @ObservationIgnored private let session: VaultSession
    @ObservationIgnored private let reader: JournalReader
    @ObservationIgnored private var stopLock: (@MainActor @Sendable () -> Void)?
    @ObservationIgnored private var observer: UUID?
    @ObservationIgnored private var isStopped = false
    /// How many views show the card of an entry: it can be in the timeline and in "A year ago".
    @ObservationIgnored private var onScreen: [String: Int] = [:]
    @ObservationIgnored private var reads: [String: (id: UUID, task: Task<Void, Never>)] = [:]
    /// The files the cards wait for, the entry itself or its pictures, until they may be shown.
    @ObservationIgnored private var waiting: [String: Set<String>] = [:]
    /// Lists after a change of the files; a change that comes meanwhile asks for one more round.
    @ObservationIgnored private var following: Task<Void, Never>?
    @ObservationIgnored private var changedAgain = false
    /// Counts the listings; only the last one is shown.
    @ObservationIgnored private var listing = 0
    /// A seam for tests: runs after a file (its path) or the list (the journal) was read, before it is shown.
    @ObservationIgnored var afterReading: (@MainActor (String) async -> Void)?

    public init(session: VaultSession, journal: String, today: JournalDate? = JournalDate(Date())) {
        self.session = session
        self.journal = journal
        self.today = today
        reader = JournalReader(vault: session.vault, keys: session.locks.sessionHolder)
        stopLock = session.locks.onLocked { [weak self] in self?.contentDidLock() }
        VaultSession.followLock(
            of: session.locks, isAlive: { [weak self] in self?.isStopped == false },
            react: { [weak self] in await self?.lockDidChange() })
        let id = UUID()
        observer = id
        session.observers.files[id] = { [weak self] changes in self?.filesDidChange(changes) }
    }

    /// The view went away: everything is dropped and nothing is followed any more.
    public func stop() {
        isStopped = true
        stopLock?()
        if let observer { session.observers.files[observer] = nil }
        onScreen = [:]
        drop(to: .loading)
    }

    // MARK: - The days

    /// Lists the entries again. The view calls it at the start; later the model follows the vault and the lock.
    public func refresh() async {
        guard !isStopped, checkWhatIsShown() else { return }
        listing += 1
        let current = listing
        let result: Result<[JournalEntry], JournalError>
        do {
            result = .success(try await session.journalEntries(of: journal))
        } catch {
            result = .failure(JournalError(error))
        }
        await afterReading?(journal)
        // It may have closed while it was listed.
        guard current == listing, !isStopped, checkWhatIsShown() else { return }
        switch result {
        case .success(let entries): show(entries)
        case .failure(let error): drop(to: .failed(error))
        }
    }

    private func show(_ entries: [JournalEntry]) {
        let new = Self.days(of: entries)
        if new != days { days = new }
        findEarlierYears()
        phase = .shown
        let paths = Set(entries.map(\.path))
        for path in Set(cards.keys).union(reads.keys) where !paths.contains(path) { forget(path) }
        for path in onScreen.keys where paths.contains(path) && reads[path] == nil {
            if cards[path] == nil { read(path) }
        }
    }

    private static func days(of entries: [JournalEntry]) -> [JournalDay] {
        var days: [JournalDay] = []
        for entry in entries {
            if days.last?.date == entry.date {
                days[days.count - 1].entries.append(entry)
            } else {
                days.append(JournalDay(date: entry.date, entries: [entry]))
            }
        }
        return days
    }

    private func findEarlierYears() {
        let found = days.filter { day in
            guard let today else { return false }
            return day.date.year < today.year && day.date.month == today.month && day.date.day == today.day
        }
        if found != earlierYears { earlierYears = found }
    }

    // MARK: - The cards

    /// The card of the entry came on the screen: the entry is read.
    public func show(_ entry: JournalEntry) {
        guard !isStopped else { return }
        onScreen[entry.path, default: 0] += 1
        if phase == .shown, cards[entry.path] == nil, reads[entry.path] == nil { read(entry.path) }
    }

    /// The card left the screen: what was read for it is dropped.
    public func hide(_ entry: JournalEntry) {
        guard let count = onScreen[entry.path] else { return }
        onScreen[entry.path] = count > 1 ? count - 1 : nil
        if count <= 1 { forget(entry.path) }
    }

    private func forget(_ path: String) {
        reads.removeValue(forKey: path)?.task.cancel()
        waiting[path] = nil
        cards[path] = nil
    }

    private func read(_ path: String) {
        reads[path]?.task.cancel()
        waiting[path] = nil
        let id = UUID()
        let task = Task { [weak self] in
            await self?.load(path, id: id)
            guard let self, reads[path]?.id == id else { return }
            reads[path] = nil
            // What it waits for may have become readable meanwhile.
            if waiting[path] != nil { checkWhatIsShown() }
        }
        reads[path] = (id, task)
    }

    /// Waits for the reads that are running (tests).
    func settle() async {
        while let read = reads.values.first { await read.task.value }
    }

    /// Whether the read is still the one for the card.
    private func isCurrent(_ path: String, _ id: UUID) -> Bool { reads[path]?.id == id && !Task.isCancelled }

    private func load(_ path: String, id: UUID) async {
        guard isCurrent(path, id) else { return }
        let (reader, index) = (reader, session.linkIndex)
        let read = await OffMain.job { () -> JournalCardState in
            switch reader.text(of: path) {
            case .content(let text):
                .card(
                    JournalCard(text) {
                        index.resolveAttachment(linkTarget: $0.target, isWikilink: $0.isWikilink, from: path)?.path
                    })
            case .locked: .locked
            case .failed: .failed
            }
        }.value
        await afterReading?(path)
        guard isCurrent(path, id) else { return }
        guard case .card(var card) = read else { return place(read, of: path) }
        // A file that came while the text was read may be what a name in it means now.
        guard isCurrent(card, of: path) else { return self.read(path) }
        // The pictures that are shown stay until the new ones are read.
        let pictures = card.pictures.prefix(pictureLimit)
        card.images = (cards[path]?.card?.images ?? [:]).filter { pictures.contains($0.key) }
        place(.card(card), of: path)

        let size = pictureSize
        for picture in pictures {
            let image = await OffMain.job { reader.picture(at: picture, maxPixels: size) }.value
            await afterReading?(picture)
            // What the check took from the card meanwhile must not come back.
            guard isCurrent(path, id), let shown = cards[path]?.card else { return }
            card.images = shown.images
            if case .content(let image) = image { card.images[picture] = image } else { card.images[picture] = nil }
            if case .locked = image { waiting[path, default: []].insert(picture) }
            place(.card(card), of: path)
        }
    }

    /// Shows what was read, as far as it may be shown now.
    private func place(_ state: JournalCardState, of path: String) {
        let files = [path] + (state.card.map { Array($0.images.keys) } ?? [])
        cards[path] = permitted(state, of: path, readable: reader.readable(files))
    }

    /// The one rule for a card, its text and its pictures: what is not among `readable` is left out, and the entry waits
    /// for it.
    private func permitted(
        _ state: JournalCardState, of path: String, readable: Set<String>
    ) -> JournalCardState {
        var isLocked = !readable.contains(path)
        if case .locked = state { isLocked = true }
        guard !isLocked else {
            waiting[path, default: []].insert(path)
            return .locked
        }
        guard case .card(var card) = state else { return state }
        for picture in card.images.keys where !readable.contains(picture) {
            card.images[picture] = nil
            waiting[path, default: []].insert(picture)
        }
        return .card(card)
    }

    /// Asks for the journal and for every card and picture whether it may be shown: at every refresh, lock and change
    /// of the files (the marks of the protected journals are files too). What may not be shown goes in this turn, and
    /// what waited and may be shown now is read. `false`: the journal itself is closed, and nothing is left.
    @discardableResult
    private func checkWhatIsShown() -> Bool {
        guard reader.canRead(journal) else {
            if phase != .locked { drop(to: .locked) }
            return false
        }
        let shown = cards.flatMap { [$0.key] + ($0.value.card.map { Array($0.images.keys) } ?? []) }
        let readable = reader.readable(shown + waiting.values.joined())
        for (path, state) in cards {
            let allowed = permitted(state, of: path, readable: readable)
            if allowed.card?.images.count != state.card?.images.count { cards[path] = allowed }
        }
        for (path, files) in waiting where !readable.isDisjoint(with: files) { read(path) }
        return true
    }

    // MARK: - The lock and changes

    private func drop(to phase: Phase) {
        listing += 1
        for read in reads.values { read.task.cancel() }
        reads = [:]
        waiting = [:]
        cards = [:]
        days = []
        earlierYears = []
        self.phase = phase
    }

    /// The notes were locked or a journal closed: what may not be shown any more goes in this turn.
    private func contentDidLock() {
        if !isStopped { checkWhatIsShown() }
    }

    /// Something was locked or unlocked: what waited for it is read again, and so is what was being read, because it
    /// may have met the old state.
    private func lockDidChange() async {
        for path in Set(waiting.keys).union(reads.keys) where phase == .shown && onScreen[path] != nil { read(path) }
        await refresh()
    }

    /// Whether the names in the entry still mean the same files: one that was missing can come, and a nearer file of
    /// the same name is shown instead of a distant one.
    private func isCurrent(_ card: JournalCard, of path: String) -> Bool {
        guard !card.sources.isEmpty else { return true }
        let index = session.linkIndex
        return card.found
            == card.sources.map {
                index.resolveAttachment(linkTarget: $0.target, isWikilink: $0.isWikilink, from: path)?.path
            }
    }

    private func filesDidChange(_ changes: (String) -> Bool) {
        checkWhatIsShown()
        // Also while the timeline is locked: the protection of the journal may have been removed on another device.
        for path in onScreen.keys where phase == .shown {
            let card = cards[path]?.card
            if changes(path) || card.map({ $0.pictures.contains(where: changes) || !isCurrent($0, of: path) }) == true {
                read(path)
            }
        }
        changedAgain = true
        guard following == nil else { return }
        following = Task { [weak self] in
            while let self, changedAgain {
                changedAgain = false
                await refresh()
            }
            self?.following = nil
        }
    }
}
