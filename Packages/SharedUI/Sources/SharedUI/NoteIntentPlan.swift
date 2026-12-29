import Foundation
import TasksKit
import VaultKit

// The rules of the App Intents (docs/10, "App Intents"): what text a Shortcut turns into and which note a name
// means. Pure, so they are tested without the system; `VaultSession+Intents.swift` writes, the app target declares
// the intents.

/// Why an intent did nothing.
public enum NoteIntentFailure: Error, Equatable, Sendable {
    /// No vault is open (and none could be opened).
    case noVault
    /// There was nothing to write.
    case empty
    /// The target is a locked note or folder: an intent never writes plain text into it.
    case locked
    /// It is not known whether the target is protected (``VaultSession/isProtectionUnclear``).
    case protectionUnclear
    /// The daily notes are switched off in this vault.
    case dailyNotesOff
    /// No note has this name.
    case notFound(String)
    /// More notes have this name; `titles` are the first few.
    case ambiguous(String, titles: [String])
    /// The notes are still being indexed, so a name cannot be looked up yet.
    case indexNotReady
    /// The data could not be written.
    case failed
}

public enum NoteIntentPlanner {
    /// The folder of the capture when the vault has no folder with the role Inbox (the default of the agent tools).
    public static let fallbackInboxFolder = "Inbox"
    /// The note that collects the tasks of the intents, in the Inbox folder (the one the agent tool `add_task` uses).
    public static let tasksNote = "Tasks.md"
    static let titleLimit = 60
    static let ambiguousListLimit = 5

    /// The title of a note made from `text`: its first non-empty line, the Markdown marks of a heading, a list or a
    /// task dropped, shortened. `fallback` when nothing is left.
    public static func title(from text: String, fallback: String) -> String {
        for line in text.split(whereSeparator: \.isNewline) {
            var title = line.trimmingCharacters(in: .whitespaces)
            title = String(title.drop(while: { $0 == "#" })).trimmingCharacters(in: .whitespaces)
            for mark in ["- [ ] ", "- [x] ", "- [X] ", "- ", "* ", "+ "] where title.hasPrefix(mark) {
                title = String(title.dropFirst(mark.count)).trimmingCharacters(in: .whitespaces)
                break
            }
            let clean = VaultSession.fileName(forTitle: title)
            if !clean.isEmpty { return String(clean.prefix(titleLimit)).trimmingCharacters(in: .whitespaces) }
        }
        return fallback
    }

    /// The line of an open task for `text` (the line breaks become spaces), with the due date when given. `nil` when
    /// nothing is left or the result is not an open task for `TasksKit`.
    public static func taskLine(from text: String, due: TaskDate? = nil) -> String? {
        let one = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }.joined(separator: " ")
        guard !one.isEmpty, var item = TaskItem.parse(line: "- [ ] " + one), item.state == .open else { return nil }
        if let due { item.setDue(TaskDue(date: due)) }
        guard let checked = TaskItem.parse(line: item.source), checked.state == .open else { return nil }
        return item.source
    }

    /// `current` with `line` added as the last line.
    public static func appending(_ line: String, to current: String) -> String {
        if current.isEmpty { return line + "\n" }
        return current + (current.hasSuffix("\n") ? "" : "\n") + line + "\n"
    }

    /// The text of a new note: `text` as it is, with `# title` first when the text does not start with a heading.
    public static func noteText(title: String, text: String) -> String {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let heading = "# " + title
        if body.isEmpty { return heading + "\n" }
        if body.hasPrefix("# ") { return body + "\n" }
        return heading + "\n\n" + body + "\n"
    }

    /// What a name asked for in "Open a note" means.
    public enum Match: Equatable, Sendable {
        case found(String)
        case ambiguous(titles: [String])
        case none
    }

    /// The note `query` names: the one whose title, file name or alias is the query (letter case, accents and
    /// width are ignored); else the only one that contains it in its title.
    public static func resolve(_ query: String, in candidates: [QuickOpenCandidate]) -> Match {
        let key = fold(query)
        guard !key.isEmpty else { return .none }
        let exact = candidates.filter { candidate in
            ([candidate.title, candidate.fileName] + candidate.aliases).contains { fold($0) == key }
        }
        if exact.count == 1, let one = exact.first { return .found(one.path) }
        if exact.count > 1 { return ambiguous(exact) }
        let partial = candidates.filter { fold($0.title).contains(key) || fold($0.fileName).contains(key) }
        if partial.count == 1, let one = partial.first { return .found(one.path) }
        return partial.isEmpty ? .none : ambiguous(partial)
    }

    private static func ambiguous(_ list: [QuickOpenCandidate]) -> Match {
        .ambiguous(titles: list.sorted { $0.path < $1.path }.prefix(ambiguousListLimit).map(\.title))
    }

    private static func fold(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }
}
