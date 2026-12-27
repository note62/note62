import Foundation
import IndexKit
import MarkdownKit
import SyncKit
import VaultKit

/// What the app knows about a note that was created on two devices and the sync engine does not (docs/06, "A note
/// created on two devices"): its stable ID, whether it is still the daily note as it was created, and whether a link
/// uses an ID.
enum VaultNewNoteRules {
    static func make(_ vault: Vault) -> NewNoteRules {
        NewNoteRules(
            id: { text in
                if case .valid(let id) = NoteIdentity.state(in: text) { id } else { nil }
            },
            withoutID: { withoutID($0) },
            withIDOf: { withID(of: $1, in: $0) },
            isUntouched: { path, text in isUntouchedDailyNote(path, text: text, in: vault) },
            isLinked: { path, id in isLinked(id, outside: path, in: vault) })
    }

    /// `text` with only the value of its ID taken out, every other byte as it is. A form that is not known well
    /// enough stays as it is, so such versions differ.
    private static func withoutID(_ text: String) -> String { replacingID(in: text, with: "") ?? text }

    /// `text` with the value of its ID replaced by the one of `other`.
    private static func withID(of other: String, in text: String) -> String? {
        // Only a value that `other` writes the same way is known to mean the same when written raw.
        guard case .valid(let id) = NoteIdentity.state(in: other), replacingID(in: other, with: "") != nil
        else { return nil }
        return replacingID(in: text, with: id)
    }

    /// `text` with `value` for its ID; only the line the app writes (`id: <value>`) is replaced, `nil` otherwise.
    private static func replacingID(in text: String, with value: String) -> String? {
        guard case .valid(let id) = NoteIdentity.state(in: text) else { return nil }
        var lines = text.components(separatedBy: "\n")
        let isDelimiter = { (line: String) in line.trimmingCharacters(in: .whitespacesAndNewlines) == "---" }
        guard let first = lines.first, isDelimiter(first),
            let close = lines.dropFirst().firstIndex(where: isDelimiter)
        else { return nil }
        let written = "id: \(id)"
        for index in 1..<close {
            let line = lines[index]
            for ending in ["", "\r"] where line.utf8.elementsEqual((written + ending).utf8) {
                lines[index] = "id: " + value + ending
                return lines.joined(separator: "\n")
            }
        }
        return nil
    }

    /// Whether `text` is what `VaultSession.openDailyNote` writes for the day of `path` with the settings and the
    /// template as they are now. A template that changed or cannot be read, or one with the time of day in it, gives
    /// `false`: nothing is guessed.
    private static func isUntouchedDailyNote(_ path: String, text: String, in vault: Vault) -> Bool {
        // Defaults that stand in for settings that cannot be read or parsed say nothing about the note.
        let loaded: VaultSettings
        switch VaultSettings.readFile(of: vault) {
        case .read(let settings, _): loaded = settings
        case .missing: loaded = VaultSettings()
        case .notDownloaded, .unreadable, .damaged: return false
        }
        var settings = vault.resolvingFolderRoles(loaded)
        settings.templatesFolder = TemplatesFolder(settings.templatesFolder, in: vault).path
        guard let day = DailyNote.date(forPath: path, settings: settings),
            VaultPath.folded(DailyNote.path(for: day, settings: settings)) == VaultPath.folded(path)
        else { return false }
        let title = DailyNote.title(for: day, settings: settings)
        var rendered: RenderedTemplate?
        if let reference = settings.dailyTemplate {
            guard let template = templatePath(reference, folder: settings.templatesFolder, in: vault),
                let source = try? vault.readNote(at: template)
            else { return false }
            rendered = NoteTemplate.render(source, title: title, date: day, now: day, settings: settings)
            // A template that says the time of day renders differently at another moment: when the note was created
            // is unknown, and a time written there may be the user's own. `{{date:HH:mm}}` takes it from the day.
            let other: TimeInterval = 3 * 3600 + 17 * 60 + 29  // after noon, so still the same day
            let again = NoteTemplate.render(
                source, title: title, date: day.addingTimeInterval(other),
                now: day.addingTimeInterval(400 * 86400 + other), settings: settings)
            guard rendered == again
            else { return false }
        }
        // Opened to be written in, or only made sure of (a capture).
        return [true, false].contains { forWriting in
            let start = DailyNoteStart.make(title: title, template: rendered, forWriting: forWriting)
            return withoutID(start.withStableID().text).utf8.elementsEqual(withoutID(text).utf8)
        }
    }

    /// The template a setting names, found as `VaultSession.resolveTemplate` finds it.
    private static func templatePath(_ reference: String, folder: String, in vault: Vault) -> String? {
        guard let tree = try? vault.scan(subtree: folder) else { return nil }
        let all = tree.notes.map { (path: $0.path, name: String($0.name.dropLast(3))) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        let key = VaultPath.folded(reference)
        return all.first { VaultPath.folded($0.path) == key }?.path
            ?? all.first { VaultPath.folded($0.name) == key }?.path
            ?? all.first { VaultPath.folded($0.path) == VaultPath.folded(reference + ".md") }?.path
    }

    /// A note other than the one at `path` mentions `id`, as a link `note62://open?…&note=<id>` does. A note that
    /// cannot be read may hold such a link, so it counts; a locked one cannot be looked into and does not.
    private static func isLinked(_ id: String, outside path: String, in vault: Vault) -> Bool {
        // A folder that cannot be listed is missing from the tree, and a link may be in it.
        guard let tree = try? vault.scan(), !tree.issues.contains(where: { $0.kind == .unreadable }) else {
            return true
        }
        let spellings = [id, NoteLink.encode(id)]
        return tree.notes.contains { note in
            guard note.path != path, note.path.lowercased().hasSuffix(".md") else { return false }
            guard let text = try? vault.readNote(at: note.path) else { return true }
            return spellings.contains { text.range(of: $0, options: .caseInsensitive) != nil }
        }
    }
}
