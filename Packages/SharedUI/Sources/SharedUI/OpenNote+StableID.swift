import EditorKit
import Foundation
import IndexKit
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
    private var asked: Set<UUID> = []
    /// Who holds an ID, by the index; nil until the session gives the index.
    var holders: (@Sendable (UUID) async throws -> [String])?
    /// The question to the index that is under way (tests wait for it).
    private(set) var pendingCheck: Task<Void, Never>?

    init(path: String) { self.path = path }

    func prepare(_ text: String) -> String {
        let id = StableNoteID.candidate(for: text, path: path)
        return StableNoteID.applying(replacements[id] ?? id, to: text)
    }

    /// Asks the index about the ID of `text` when it was not asked yet; `resolved` runs when the ID belongs to a note
    /// whose path sorts first (this note takes another one then). `delay` waits for a pause in typing first.
    func check(_ text: @escaping @MainActor () -> String, delay: Duration = .zero, resolved: @escaping () -> Void) {
        guard let holders else { return }
        pendingCheck?.cancel()
        let path = path
        pendingCheck = Task { [weak self] in
            if delay > .zero {
                guard (try? await Task.sleep(for: delay)) != nil else { return }
            }
            guard let self else { return }
            let id = StableNoteID.candidate(for: text(), path: path)
            guard !asked.contains(id) else { return }
            asked.insert(id)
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

    /// Lets the note ask the index which notes hold its ID (`holders`, ``VaultIndex/notes(stableID:)``). When one whose
    /// path sorts first holds it, the note takes the ID derived for a copy instead: the editor shows it while nothing
    /// is unsaved (``EditorSession/prepareAgain()``), and the next save writes it. The ID is asked about again when an
    /// edit changes it (an ID pasted from another note), once typing pauses.
    public func resolveStableID(holders: @escaping @Sendable (UUID) async throws -> [String]) {
        guard let stableID else { return }
        stableID.holders = holders
        stableID.check(
            { [editor] in editor.baseline },
            resolved: { [weak self] in
                guard let self, !closed else { return }
                editor.prepareAgain()
            })
    }

    /// The text changed by an edit: an ID that is new to the note is checked once typing pauses.
    func stableIDTextDidChange() {
        guard let stableID, stableID.holders != nil, editor.isDirty else { return }
        stableID.check({ [editor] in editor.text }, delay: .milliseconds(300), resolved: {})
    }
}
