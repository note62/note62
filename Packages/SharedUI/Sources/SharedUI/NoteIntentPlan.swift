import Foundation
import TasksKit
import VaultKit

// The rules of the App Intents (docs/10, "App Intents"): what text a Shortcut turns into. Pure, so they are tested
// without the system; `VaultSession+Intents.swift` writes, the app target declares the intents.

/// Why an intent did nothing.
public enum NoteIntentFailure: Error, Equatable, Sendable {
    /// No vault is open (and none could be opened).
    case noVault
    /// There was nothing to write.
    case empty
    /// The target is a locked note or folder: an intent never writes plain text into it.
    case locked
    /// It is not known whether the target is protected (a mark of a protected folder is not downloaded).
    case protectionUnclear
    /// The daily notes are switched off in this vault.
    case dailyNotesOff
    /// The note a shortcut remembers is not there, or an intent may not use it (protected, in an excluded folder).
    case noteGone
    /// The folder is not there, or an intent may not use it.
    case folderGone
    /// The template is not there, or an intent may not use it.
    case templateGone
    /// The journal is not there, or an intent may not use it (excluded, or protected and not allowed on this device).
    case journalGone
    /// The journal is protected and its public key cannot be read here: nothing is written readable instead.
    case journalKeysMissing
    /// The note is open and its text cannot be saved (a conflict nobody settled, a failed write).
    case notSaved
    /// The day has a record already, so the value given for it was not written.
    case habitHasRecord
    /// The device is locked and the vault cannot be read.
    case deviceLocked
    /// The notes are still being indexed, so a name cannot be looked up yet.
    case indexNotReady
    /// The data could not be written.
    case failed

    /// The failure as a locked device explains it: the vault could not be opened, read or written, and nothing was
    /// written. The others have their own reason and would be the same on an unlocked device.
    public func onDevice(locked: Bool) -> NoteIntentFailure {
        switch self {
        case .noVault, .indexNotReady, .failed: locked ? .deviceLocked : self
        default: self
        }
    }
}

public enum NoteIntentPlanner {
    /// The folder of the capture when the vault has no folder with the role Inbox (the default of the agent tools).
    public static let fallbackInboxFolder = "Inbox"
    /// The note that collects the tasks of the intents, in the Inbox folder (the one the agent tool `add_task` uses).
    public static let tasksNote = "Tasks.md"
    static let titleLimit = 60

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

    /// The line of an open task for `text` (the line breaks become spaces), with the due date, the priority and the tag
    /// when given. `nil` when nothing is left or the result is not an open task with that tag for `TasksKit`.
    public static func taskLine(
        from text: String, due: TaskDate? = nil, priority: TaskPriority? = nil, tag: String? = nil
    ) -> String? {
        var one = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }.joined(separator: " ")
        guard !one.isEmpty else { return nil }
        let tag = tag.map(tagName) ?? ""
        if !tag.isEmpty { one += " #" + tag }
        guard var item = TaskItem.parse(line: "- [ ] " + one), item.state == .open else { return nil }
        if let due { item.setDue(TaskDue(date: due)) }
        if let priority { item.setPriority(priority) }
        guard let checked = TaskItem.parse(line: item.source), checked.state == .open else { return nil }
        guard tag.isEmpty || checked.tags.contains(where: { $0.lowercased() == tag.lowercased() }) else { return nil }
        return item.source
    }

    /// A tag as it is written behind `#`: somebody types or says it with `#`, or as more words.
    static func tagName(_ text: String) -> String {
        String(text.split(whereSeparator: \.isWhitespace).joined(separator: "-").drop { $0 == "#" })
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
}
