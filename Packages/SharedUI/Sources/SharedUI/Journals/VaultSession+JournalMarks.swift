import Foundation
import VaultKit

// The marks of the journals go with their folders (ADR 0015): a rename and a move take them along, the trash takes
// them away and its undo gives them back.

extension VaultSession {
    /// Journals that were renamed or moved and whose mark could not be written at the new place; the app tells the
    /// user and clears it.
    public var unmarkedJournals: [String] {
        get { items.unmarkedJournals }
        set { items.unmarkedJournals = newValue }
    }

    /// The folders that cannot be a journal: the archive, the templates and the daily notes (when they are used).
    var foldersNotForJournals: [String] {
        [vault.folderRoles[.archive], settings.templatesFolder, dailyNotesEnabled ? settings.dailyFolder : nil]
            .compactMap { $0 }.filter { !$0.isEmpty }
    }

    func isReservedForJournals(_ path: String) -> Bool {
        foldersNotForJournals.contains { Self.journalKey($0) == Self.journalKey(path) }
    }

    /// Refuses a rename or a move that would put a journal into another one, or make it one of the folders that
    /// cannot be a journal.
    func refuseJournalMove(from source: String, to destination: String) throws {
        let journals = JournalStore(vault: vault).marks().journals.map(\.path)
        let moving = journals.filter { Self.isJournal($0, atOrBelow: source) }
        for journal in moving {
            let target = Self.journal(journal, movedFrom: source, to: destination)
            let key = Self.journalKey(target)
            let isNested = journals.contains {
                // A mark of the very same path has no folder: something would be at the destination otherwise.
                !moving.contains($0) && Self.journalKey($0) != key && Self.isJournal(target, atOrBelow: $0)
            }
            if isNested || (key != Self.journalKey(journal) && isReservedForJournals(target)) {
                throw RefactorError.refactor(.invalidDestination(destination))
            }
        }
    }

    /// The marks follow a renamed or moved folder. Returns the journals whose mark could not be written at the new
    /// place: the folder there is not a journal any more. A mark that was left at the new place by a folder deleted
    /// outside Note62 goes first: it does not make a journal of the folder that came there.
    func remapJournals(_ moves: [(from: String, to: String)]) -> [String] {
        let store = JournalStore(vault: vault)
        let journals = store.marks().journals.map(\.path)
        var failed: [String] = []
        for move in journals.isEmpty ? [] : moves {
            let moving = journals.filter { Self.isJournal($0, atOrBelow: move.from) }
            for old in journals where !moving.contains(old) && Self.isJournal(old, atOrBelow: move.to) {
                try? store.remove(old)
            }
            for journal in moving {
                let target = Self.journal(journal, movedFrom: move.from, to: move.to)
                do { try store.move(from: journal, to: target) } catch { failed.append(target) }
            }
        }
        return failed
    }

    /// Removes the marks at and below a folder that went to the trash; returns them for the undo.
    nonisolated static func takeJournals(under path: String, in vault: Vault) -> [JournalSettings] {
        let store = JournalStore(vault: vault)
        let journals = store.marks().journals.filter { isJournal($0.path, atOrBelow: path) }
        // A mark that cannot be removed does no harm: a mark without a folder is no journal.
        if !journals.isEmpty { try? store.remove(path) }
        return journals
    }

    /// Marks the journals of a folder that is about to come back from the trash, before it does: at no moment is it an
    /// ordinary folder that agents read. Returns the marks it made, for ``takeBackJournals(_:in:)``.
    nonisolated static func giveBackJournals(_ journals: [JournalSettings], in vault: Vault) -> [String] {
        let store = JournalStore(vault: vault)
        return journals.filter {
            // A journal made at that path meanwhile keeps its settings.
            store.settings(of: $0.path) == nil && (try? store.create($0, forbidding: [])) != nil
        }.map(\.path)
    }

    /// The folder did not come back: the marks made for it go.
    nonisolated static func takeBackJournals(_ paths: [String], in vault: Vault) {
        for path in paths { try? JournalStore(vault: vault).remove(path) }
    }

    /// The journals that came back from the trash without their mark.
    func journalsWithoutMark(among restored: [TrashedItem]) -> [String] {
        let journals = restored.flatMap(\.journals).map(\.path)
        guard !journals.isEmpty else { return [] }
        let marked = Set(JournalStore(vault: vault).marks().journals.map { Self.journalKey($0.path) })
        return journals.filter { !marked.contains(Self.journalKey($0)) }
    }

    /// Where `path`, at or below `source`, is after the move. The letter case of `source` does not matter.
    nonisolated private static func journal(
        _ path: String, movedFrom source: String, to destination: String
    ) -> String {
        let rest = VaultPath.components(path).dropFirst(VaultPath.components(source).count)
        return (VaultPath.components(destination) + rest).joined(separator: "/")
    }

    /// Paths compared like ``JournalStore`` compares them.
    nonisolated private static func journalKey(_ path: String) -> String {
        VaultPath.components(path).map(VaultPath.folded).joined(separator: "/")
    }

    nonisolated private static func isJournal(_ path: String, atOrBelow folder: String) -> Bool {
        VaultPath.isDescendant(journalKey(path), of: journalKey(folder))
    }
}
