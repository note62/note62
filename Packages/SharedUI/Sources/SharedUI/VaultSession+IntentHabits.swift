import Foundation
import TasksKit
import VaultKit

// Checking a habit from Shortcuts and Siri (docs/10, "App Intents"). A habit is a note, so it is remembered, offered
// and refused by the rules of the notes in `VaultSession+IntentNotes.swift`.
extension VaultSession {
    /// The habits that fit `query` (all for an empty one), by name.
    public func intentHabits(
        matching query: String = "", settings: SpotlightSettings = SpotlightSettings()
    ) async -> [IntentNote] {
        guard let closed = foldersClosedToIntents(), let paths = try? await index?.habitPaths() else { return [] }
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let offered = paths.filter { Self.isOffered($0, closed: closed, settings: settings) }
            .map { (path: $0, title: Self.habitName($0)) }
            .filter { query.isEmpty || $0.title.localizedStandardContains(query) }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        return await described(offered)
    }

    /// The habits of identifiers that are there and offered; the others are left out.
    public func intentHabits(
        with ids: [IntentNoteID], settings: SpotlightSettings = SpotlightSettings()
    ) async -> [IntentNote] {
        var habits: [IntentNote] = []
        for id in ids {
            guard let path = try? await usablePath(of: id, settings), isHabit(path) else { continue }
            habits.append(IntentNote(id: id, title: Self.habitName(path), folder: VaultPath.parent(of: path)))
        }
        return habits
    }

    /// Whether a shortcut should ask what to write behind the date: the newest day of the record has a text there
    /// (minutes, a count) and `day` is not recorded yet.
    public func intentHabitTakesValue(
        _ id: IntentNoteID, on day: TaskDate? = nil, settings: SpotlightSettings = SpotlightSettings()
    ) async throws -> Bool {
        let path = try await usablePath(of: id, settings)
        let entries = HabitRecord(note: intentWriter(of: path).session.currentText(ofNote: path) ?? "").entries
        guard let day = day ?? habitToday, !entries.contains(where: { $0.date == day }) else { return false }
        return entries.max { $0.date < $1.date }.map { !$0.note.isEmpty } ?? false
    }

    /// Checks a habit for `day`, today by default, with `value` behind the date. A day that is checked already is
    /// left as it is.
    /// - Returns: the name of the habit.
    /// - Throws: ``NoteIntentFailure/habitHasRecord`` when the day has a record and `value` is not in it.
    @discardableResult
    public func intentCheckHabit(
        _ id: IntentNoteID, on day: TaskDate? = nil, value: String = "",
        settings: SpotlightSettings = SpotlightSettings()
    ) async throws -> String {
        let path = try await usablePath(of: id, settings)
        guard isHabit(path) else { throw NoteIntentFailure.noteGone }
        let (writer, open) = intentWriter(of: path)
        guard let today = writer.habitToday, let day = Optional(day ?? today), day <= today else {
            throw NoteIntentFailure.failed
        }
        let value = value.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let recorded = HabitRecord(note: writer.currentText(ofNote: path) ?? "").entries.filter { $0.date == day }
        if !recorded.isEmpty {
            guard value.isEmpty || recorded.contains(where: { $0.note == value }) else {
                throw NoteIntentFailure.habitHasRecord
            }
            // It may be in the editor only.
            if let open { try await Self.savedChange(of: open) {} }
            return Self.habitName(path)
        }
        let check = {
            guard writer.setHabit(atPath: path, checked: true, on: day, comment: value) else {
                // The shortcut says it, not the window.
                writer.dismissHabitFailure()
                throw NoteIntentFailure.failed
            }
        }
        if let open { try await Self.savedChange(of: open, check) } else { try check() }
        writer.refreshHabits()
        return Self.habitName(path)
    }

    private func isHabit(_ path: String) -> Bool {
        intentWriter(of: path).session.currentText(ofNote: path).flatMap(HabitGoal.of(note:)) != nil
    }

    /// The name a habit has in the app (``Habit/name``).
    private static func habitName(_ path: String) -> String {
        let file = VaultPath.name(of: path)
        return file.lowercased().hasSuffix(".md") ? String(file.dropLast(3)) : file
    }
}
