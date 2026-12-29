import Foundation
import LockKit
import MarkdownKit
import VaultKit

// Changes of an entry that exists (ADR 0015): its date, and its end when it was left empty.

extension VaultSession {
    /// The rename that gives an entry another date; `nil` when it has the date already. The date of an entry is the one
    /// in its name: the number is the next one of the new day, a title stays. It is a normal rename, so the caller
    /// submits the model and the links to the entry are changed, with the preview when other notes change. A title that
    /// a rename would not keep as it is (a `?` from another app, or `.md` at its end) is refused with `invalidName`.
    public func journalDateChange(
        of entry: JournalEntry, in journal: String, to date: JournalDate
    ) async throws -> RefactorModel? {
        guard date != entry.date else { return nil }
        guard !vault.isInClosedJournal(entry.path) else { throw JournalError.locked }
        // Entries in subfolders count too, as for a new entry.
        let taken = try await journalEntries(of: journal).map(\.name.fileName)
        // It may have closed while the names were listed.
        guard !vault.isInClosedJournal(entry.path) else { throw JournalError.locked }
        guard let model = renameModel(for: entry.path) else { throw JournalError.notFound(entry.path) }
        let name = entry.name.fileName(on: date, among: taken)
        // The rename adds the extensions itself.
        let plain = name.dropLast(entry.name.isProtected ? Vault.lockedSuffix.count : 0)
        model.name = String(plain.dropLast(".md".count))
        guard let item = root.item(at: entry.path), let renamed = try? Self.itemName(model.name, like: item),
            renamed == plain
        else { throw JournalError.invalidName }
        return model
    }

    /// Removes an entry that was left empty: the view calls it when the person leaves the entry and its text is saved.
    /// Only while nobody has it open, and only when there is no text and no other property than those the app writes.
    /// What is in a closed journal is not read, so it stays: a view that closes the journal when the person leaves
    /// calls this first. Returns whether the entry is gone.
    @discardableResult
    public func removeEmptiedJournalEntry(at path: String) async -> Bool {
        await removeEmptiedJournalEntry(at: path, beforeRemoval: {})
    }

    /// `beforeRemoval` runs after the last check, right before the file goes (tests).
    func removeEmptiedJournalEntry(at path: String, beforeRemoval: @MainActor () -> Void) async -> Bool {
        let isInUse = { [self] in
            // A window that is still reading the entry counts too.
            !Self.editors(ofVault: self.vault.id, at: path).isEmpty || busyError(for: path) != nil
                || ([self] + siblingSessions()).contains { $0.note.path == path } || self.vault.isInClosedJournal(path)
        }
        guard !isInUse() else { return false }
        let (vault, reader) = (vault, JournalReader(vault: vault, keys: locks.sessionHolder))
        let empty = await OffMain.job { Self.isJournalEntry(path, in: vault) ? reader.emptyEntry(at: path) : nil }.value
        guard let empty, !isInUse(), !isStopped else { return false }
        // Until it is gone and the windows know it, nothing opens the entry (like ``trashItem(_:)``).
        let windows = [self] + siblingSessions()
        let key = VaultPath.normalized(path)
        for window in windows { window.items.beingTrashed.insert(key) }
        defer { for window in windows { window.items.beingTrashed.remove(key) } }
        beforeRemoval()
        let removed = await OffMain.job { Self.remove(path, ifItHolds: empty, in: vault) }.value
        if removed {
            for window in windows { window.closeTabsOfVanishedNote(path) }
            await handle([.changed(path)])
        }
        return removed
    }

    nonisolated static func isJournalEntry(_ path: String, in vault: Vault) -> Bool {
        let parts = VaultPath.components(path)
        return JournalStore(vault: vault).marks().journals.contains { journal in
            guard VaultPath.isDescendant(path, of: journal.path) else { return false }
            let inside = parts.dropFirst(VaultPath.components(journal.path).count).joined(separator: "/")
            return JournalEntryName.entry(at: inside) != nil
        }
    }
}

extension JournalReader {
    /// The properties the app writes into an entry by itself, each on one line.
    private static let ownProperties = [Frontmatter.noteIDKey, "place"]
    /// A file that is longer than this is not empty.
    private static let maxEmptyBytes = 64 * 1024

    /// The bytes of the file at `path` when the entry has no content; `nil` when it has some or cannot be read.
    func emptyEntry(at path: String) -> Data? {
        let read = bytes(of: path, maxBytes: Self.maxEmptyBytes)
        guard case .content(let (stored, plain)) = read, let text = NoteText.decode(plain), Self.isEmpty(text)
        else { return nil }
        return stored
    }

    static func isEmpty(_ text: String) -> Bool {
        let isBlank = { (text: String) in text.allSatisfy(\.isWhitespace) }
        guard let frontmatter = MarkdownDocument(text).frontmatter else { return isBlank(text) }
        let units = Array(text.utf16).dropFirst(frontmatter.location.range.upperBound)
        guard isBlank(String(decoding: units, as: UTF16.self)), frontmatter.error == nil,
            frontmatter.noteIDState != .unreadable
        else { return false }
        // Whatever else there is (a comment, a list, a text over more lines) was written by somebody.
        let isPlain = frontmatter.entries.allSatisfy { $0.value == .null || $0.value.scalarText != nil }
        // A `#` starts a comment, unless it is in the place as the app writes it (`place: "Pier #4"`).
        let place = frontmatter["place"]?.scalarText.map {
            FrontmatterEditing.yamlLines(key: "place", value: .text($0))
        }
        // Every property has one line: a line more belongs to a value over more lines, whatever it looks like.
        let lines = frontmatter.yaml.split(whereSeparator: \.isNewline).map(String.init).filter { !isBlank($0) }
        return isPlain && lines.count == frontmatter.entries.count
            && lines.allSatisfy { line in
                place == [line] || !line.contains("#") && ownProperties.contains { line.hasPrefix($0 + ":") }
            }
    }
}
