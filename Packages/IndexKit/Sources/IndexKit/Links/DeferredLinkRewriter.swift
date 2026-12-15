import Foundation
import MarkdownKit
import VaultKit

/// Fixes the links in the text of a note that was not readable when other items were renamed or moved (a locked note,
/// docs/16): the moves are replayed on its text later, from the list of moves that was kept for it.
///
/// The index does not know the links of such a note, so the rewrite works on the text alone. The vault as it was before
/// each move is rebuilt from the vault as it is now (the moves are taken back one by one). A link that was fixed
/// already points to the new name, which did not exist before the move, so it is left alone: replaying a move on a
/// text that has it already changes nothing, and the moves of a chain (`A` to `B`, then `B` to `C`) can be replayed on
/// a text that has seen none, the first, or both of them.
///
/// The text alone cannot tell a link that was fixed already from an original link to another item that has the name
/// the moved item got (`[[B]]` after `A` became `B` while `folder/B` exists). The caller therefore says which steps it
/// knows to be applied to the note already (`appliedSteps`, from the per-note progress of the journal): those are not
/// replayed. On a step that is not applied the text is the text before the step, so a link to an item that did not
/// move but would resolve elsewhere after the step is written so that it keeps its target (`[[folder/B]]`).
public struct DeferredLinkRewriter: Sendable {
    /// A note of the vault as it is now.
    public struct Note: Sendable, Equatable {
        public var path: String
        public var aliases: [String]

        public init(path: String, aliases: [String] = []) {
            self.path = path
            self.aliases = aliases
        }
    }

    /// One item that moved (a note, an attachment or a folder with everything below it).
    public struct Move: Sendable, Equatable {
        public var from: String
        public var to: String

        public init(from: String, to: String) {
            self.from = from
            self.to = to
        }
    }

    /// A link that could not be fixed, to be shown for a manual repair.
    public struct Issue: Sendable, Equatable {
        /// 1-based line, 0 when the whole note is meant.
        public var line: Int
        public var message: String
    }

    public struct Result: Sendable, Equatable {
        /// The text with the links fixed (the same text when nothing changes).
        public var text: String
        public var rewrittenLinkCount: Int
        public var issues: [Issue]
        /// False when a step could not be replayed reliably (the vault as it was before it cannot be rebuilt): the text
        /// is the one that came in, and the records for it must stay.
        public var isComplete = true

        public var isChanged: Bool { rewrittenLinkCount > 0 }
    }

    private let current: LinkSnapshot
    /// The folders of the vault now, by `Keys.path`: a move whose destination is one of them moved a folder.
    private let folders: Set<String>

    /// `notes`, `files` (attachments, by their readable names) and `folders` as the vault is now.
    public init(notes: [Note], files: [String], folders: [String] = []) {
        current = LinkSnapshot(notes: notes.map { LinkSnapshot.Note(path: $0.path, aliases: $0.aliases) }, files: files)
        self.folders = Set(folders.map(Keys.path))
    }

    /// The text of the note at `path` (where it is now) after the `steps` were replayed on it, oldest first; each
    /// step is the set of moves of one operation. `appliedSteps` are the indices of the steps that are known to be in
    /// the text already; they are skipped.
    public func rewrite(
        _ text: String, at path: String, steps: [[Move]], appliedSteps: Set<Int> = []
    ) -> Result {
        let maps = steps.map { step in PathMap(moves: step.map { PathMap.Move(from: $0.from, to: $0.to) }) }
        let reverses = steps.map { step in PathMap(moves: step.map { PathMap.Move(from: $0.to, to: $0.from) }) }
        // The vault and the note as they were after each step (the last one is now).
        let current = Self.withMovedItems(current, folders: folders, steps: steps, maps: maps)
        var after = [LinkSnapshot](repeating: current, count: steps.count)
        var paths = [String](repeating: path, count: steps.count + 1)
        if !steps.isEmpty {
            for step in stride(from: steps.count - 1, to: 0, by: -1) {
                after[step - 1] = after[step].applying(reverses[step])
            }
            for step in stride(from: steps.count, to: 0, by: -1) {
                paths[step - 1] = reverses[step - 1].apply(paths[step])
            }
        }

        var result = Result(text: text, rewrittenLinkCount: 0, issues: [])
        // A path that was used again after a move (`A` renamed to `B`, then a new `A` made) gives two notes at one path
        // when the move is taken back: which of them a link meant cannot be told, so nothing is rewritten.
        let before = steps.indices.map { after[$0].applying(reverses[$0]) }
        // Only a step that is replayed needs its vault rebuilt; one the note has already is not looked at.
        if steps.indices.contains(where: { !appliedSteps.contains($0) && before[$0].hasDuplicatePaths }) {
            result.isComplete = false
            result.issues.append(
                Issue(
                    line: 0,
                    message: "A name was used again after an item was moved, so the links cannot be fixed safely."))
            return result
        }
        for step in steps.indices where !appliedSteps.contains(step) {
            let before = before[step]
            var warnings: [LinkWarning] = []
            let context = LinkRefactor.LinkEditContext(
                path: paths[step], map: maps[step], before: before, after: after[step], keepBrokenPaths: false)
            do {
                let edit = try LinkRefactor.editedText(result.text, in: context, warnings: &warnings)
                if let edit {
                    result.text = edit.newText
                    result.rewrittenLinkCount += edit.rewrites.count
                }
            } catch LinkRefactorError.rewriteFailed(_, let line) {
                result.issues.append(
                    Issue(line: line + 1, message: "The links in the note cannot be rewritten safely."))
            } catch {
                result.issues.append(Issue(line: 0, message: "The links in the note cannot be rewritten."))
            }
            for warning in warnings { result.issues.append(Issue(line: 0, message: warning.message)) }
        }
        return result
    }

    /// The vault now, with the moved notes and files that are not in it any more (deleted or in the trash since) put
    /// back where their moves took them: without them the vault before a move has no target for the links to the
    /// moved item, the links would be left as they are and the step stamped as applied, so restoring the item would
    /// not fix them. Plain notes got those links rewritten at the move. A folder that is gone cannot be put back (what
    /// was in it is not known).
    private static func withMovedItems(
        _ current: LinkSnapshot, folders: Set<String>, steps: [[Move]], maps: [PathMap]
    ) -> LinkSnapshot {
        var notes = current.notes
        var files = current.files
        var added: Set<String> = []
        for (index, step) in steps.enumerated() {
            for move in step {
                let now = maps[(index + 1)...].reduce(move.to) { $1.apply($0) }
                let key = Keys.path(now)
                guard !added.contains(key), !folders.contains(key), !current.containsNote(at: now),
                    !current.containsFile(at: now)
                else {
                    continue
                }
                let ext = (now as NSString).pathExtension.lowercased()
                if ext == "md" {
                    notes.append(LinkSnapshot.Note(path: now, aliases: []))
                } else if !ext.isEmpty {
                    files.append(now)
                } else {
                    continue
                }
                added.insert(key)
            }
        }
        return added.isEmpty ? current : LinkSnapshot(notes: notes, files: files)
    }
}
