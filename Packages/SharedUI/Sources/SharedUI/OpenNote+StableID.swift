import EditorKit
import Foundation
import IndexKit
import MarkdownKit
import VaultKit

/// The stable ID an open note shows and saves (docs/02, "Stable note ID"): its valid ID, else the one derived from its
/// path, or, when the index says another note whose path sorts first holds that ID, one derived from it. The editor has
/// it from the start (``EditorSession/prepare``), so nothing about it is an edit: it reaches the disk with the first
/// save after an edit of the user. A save also repairs an ID the user deleted, made invalid or pasted from another note
/// (``EditorSession/repairForSave()``).
@MainActor
final class StableIDPreparation {
    let path: String
    /// The IDs the index made the note give up, with the ones it takes instead.
    private var replacements: [UUID: UUID] = [:]
    /// The IDs the index was asked about (or is being asked about).
    private(set) var asked: Set<UUID> = []
    /// Who holds an ID, by the index; nil until the session gives the index.
    var holders: (@Sendable (UUID) async throws -> [String])?
    /// An answer of the index that the editor could not show yet (the note was unsaved or being written).
    var deferred = false
    /// The question to the index that is under way (tests wait for it).
    private(set) var pendingCheck: Task<Void, Never>?

    init(path: String) { self.path = path }

    func prepare(_ text: String) -> String {
        let id = StableNoteID.candidate(for: text, path: path)
        return StableNoteID.applying(replacements[id] ?? id, to: text)
    }

    /// Asks the index about the ID of `text` when it was not asked yet; `resolved` runs when the ID belongs to a note
    /// whose path sorts first (this note takes another one then).
    func check(_ text: String, resolved: @escaping () -> Void) {
        guard let holders else { return }
        let path = path
        let id = StableNoteID.candidate(for: text, path: path)
        guard !asked.contains(id) else { return }
        asked.insert(id)
        pendingCheck = Task { [weak self] in
            guard let self else { return }
            guard let paths = try? await holders(id) else {
                asked.remove(id)
                return
            }
            let new = StableNoteID.resolving(id, path: path, holders: paths)
            guard new != id else { return }
            replacements[id] = new
            resolved()
        }
    }
}

extension OpenNote {
    /// Whether the file is a note (`.md`, also a locked one): diagram sources and data files get no ID.
    nonisolated static func takesStableID(_ path: String) -> Bool {
        String(path.dropLast(lockedSuffix(of: path).count)).lowercased().hasSuffix(".md")
    }

    /// A save of an editor that does not show the ID (the quick note desk): what it stores and what the file is
    /// expected to be. A note the save creates gets a random ID (docs/02, "New notes"); the file may then differ from
    /// what the editor knows only by that ID, which counts as no change, and the note keeps it. A note without an ID
    /// that is already there gets none.
    nonisolated static func hiddenIDWrite(
        _ text: String, expected: String, vault: Vault, path: String
    ) -> (text: String, expected: String) {
        guard takesStableID(path) else { return (text, expected) }
        let disk: String
        do {
            disk = try vault.readNote(at: path)
        } catch VaultError.notFound {
            guard expected.isEmpty, !StableNoteID.hasValidID(text) else { return (text, expected) }
            return (StableNoteID.newNote(text), expected)
        } catch {
            return (text, expected)
        }
        let onlyTheID =
            disk != expected && !StableNoteID.hasValidID(expected)
            && NoteIdentity.visibleText(NoteText.withLineFeeds(disk)) == NoteText.withLineFeeds(expected)
        let base = onlyTheID ? disk : expected
        return (StableNoteID.keepingID(of: base, in: text), base)
    }

    /// Lets the note ask the index which notes hold its ID (`holders`, ``VaultIndex/notes(stableID:)``). When one whose
    /// path sorts first holds it, the note takes the ID derived for a copy instead: the editor shows it while nothing
    /// is unsaved (``EditorSession/prepareAgain()``), and the next save after an edit writes it. A save asks again
    /// about an ID the index was not asked about (one pasted from another note).
    public func resolveStableID(holders: @escaping @Sendable (UUID) async throws -> [String]) {
        guard let stableID else { return }
        stableID.holders = holders
        checkStableID()
    }

    /// Asks the index about the ID of the text on disk (``resolveStableID(holders:)``); after a save too. An answer
    /// that came while the note was unsaved or being written is applied after the save that follows.
    func checkStableID() {
        guard let stableID else { return }
        if stableID.deferred, !closed {
            stableID.deferred = !editor.prepareAgain()
        }
        stableID.check(editor.baseline) { [weak self] in
            guard let self, !closed else { return }
            stableID.deferred = !editor.prepareAgain()
        }
    }
}
