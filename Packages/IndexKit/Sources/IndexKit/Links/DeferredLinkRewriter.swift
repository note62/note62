import Foundation
import MarkdownKit
import VaultKit

/// Fixes the links in the text of a note that was not readable when other items were renamed or moved (a locked note,
/// docs/16): the moves are replayed on its text later, from the list of moves that was kept for it.
///
/// The index does not know the links of such a note, so the rewrite works on the text alone. The vault as it was before
/// each move is rebuilt from the vault as it is now (the moves are taken back one by one), and a link is rewritten
/// only when it resolved to the moved item before the move. A link that was fixed already points to the new name,
/// which did not exist before the move, so it is left alone: replaying a move on a text that has it already changes
/// nothing, and the moves of a chain (`A` to `B`, then `B` to `C`) can be replayed on a text that has seen none, the
/// first, or both of them.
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

        public var isChanged: Bool { rewrittenLinkCount > 0 }
    }

    private let current: LinkSnapshot

    /// `notes` and `files` (attachments, by their readable names) as the vault is now.
    public init(notes: [Note], files: [String]) {
        current = LinkSnapshot(notes: notes.map { LinkSnapshot.Note(path: $0.path, aliases: $0.aliases) }, files: files)
    }

    /// The text of the note at `path` (where it is now) after the `steps` were replayed on it, oldest first; each
    /// step is the set of moves of one operation.
    public func rewrite(_ text: String, at path: String, steps: [[Move]]) -> Result {
        let maps = steps.map { step in PathMap(moves: step.map { PathMap.Move(from: $0.from, to: $0.to) }) }
        let reverses = steps.map { step in PathMap(moves: step.map { PathMap.Move(from: $0.to, to: $0.from) }) }
        // The vault and the note as they were after each step (the last one is now).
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
        for step in steps.indices {
            let before = after[step].applying(reverses[step])
            var warnings: [LinkWarning] = []
            let context = LinkRefactor.LinkEditContext(
                path: paths[step], map: maps[step], before: before, after: after[step], keepBrokenPaths: false,
                movedTargetsOnly: true)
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
}
