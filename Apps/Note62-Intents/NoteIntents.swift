import AppIntents
import Foundation
import SharedUI
import TasksKit

// The App Intents of Note62 (docs/10). They run in the app, so the writes go through a session of the vault like
// everything else. Those that show a note open the app (`openAppWhenRun`), the others run in the background. What they
// do is `VaultSession+Intents.swift` and `VaultSession+IntentNotes.swift`, tested without the system.

struct NewNoteIntent: AppIntent {
    static let title: LocalizedStringResource = "New Note"
    static let description = IntentDescription(
        "Makes a note and opens it. Without a folder it goes to the Inbox, or where the template says.")
    static let openAppWhenRun = true

    @Parameter(title: "Title") var noteTitle: String
    @Parameter(title: "Text") var text: String?
    @Parameter(title: "Folder", optionsProvider: FolderOptions()) var folder: String?
    @Parameter(title: "Template", optionsProvider: TemplateOptions()) var template: String?

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        _ = try await performNoteIntent(opensNote: true) {
            try await $0.intentCreateNote(
                title: noteTitle, text: text ?? "", folder: folder, template: template,
                settings: IntentPlatform.exclusions())
        }
        return .result(dialog: "The note was created.")
    }
}

struct AddToInboxIntent: AppIntent {
    static let title: LocalizedStringResource = "Add to Inbox"
    static let description = IntentDescription("Saves a text as a new note in the Inbox.")
    static let supportedModes: IntentModes = .background

    @Parameter(title: "Text") var text: String

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        let waits = try await performOrLeave(.inbox, text) { _ = try await $0.intentAddToInbox(text) }
        return .result(
            dialog: waits ? "Saved. Note62 adds it after you unlock the device." : "Added to the Inbox.")
    }
}

struct AddTaskIntent: AppIntent {
    static let title: LocalizedStringResource = "Add Task"
    static let description = IntentDescription("Adds a task to a note, or to the Inbox when you choose none.")
    static let supportedModes: IntentModes = .background

    @Parameter(title: "Task") var text: String
    @Parameter(title: "Due Date", kind: .date) var due: Date?
    @Parameter(title: "Priority") var priority: TaskPriorityOption?
    @Parameter(title: "Tag") var tag: String?
    @Parameter(title: "Note") var note: NoteEntity?

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        let date = due.flatMap { TaskDate($0, in: .current) }
        let target = try note.map { note in
            guard let id = IntentNoteID(note.id) else { throw NoteIntentError(failure: .noteGone) }
            return id
        }
        let write: @MainActor (VaultSession) async throws -> Void = {
            _ = try await $0.intentAddTask(
                text, due: date, priority: priority?.value, tag: tag, note: target,
                settings: IntentPlatform.exclusions())
        }
        var waits = false
        let line = NoteIntentPlanner.taskLine(from: text, due: date, priority: priority?.value, tag: tag)
        if target == nil, let line {
            waits = try await performOrLeave(.task, line, write)
        } else {
            try await performInBackground(vault: target?.vault, needsIndex: target != nil, writes: true, write)
        }
        return .result(
            dialog: waits ? "Saved. Note62 adds it after you unlock the device." : "The task was added.")
    }
}

struct AppendToNoteIntent: AppIntent {
    static let title: LocalizedStringResource = "Append to Note"
    static let description = IntentDescription("Adds a text to the end of a note.")
    static let supportedModes: IntentModes = .background
    /// The note is chosen by its name, and names of notes are for the unlocked device.
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @Parameter(title: "Text") var text: String
    @Parameter(title: "Note") var note: NoteEntity

    static var parameterSummary: some ParameterSummary {
        Summary("Append \(\.$text) to \(\.$note)")
    }

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let id = IntentNoteID(note.id) else { throw NoteIntentError(failure: .noteGone) }
        _ = try await performInBackground(vault: id.vault, needsIndex: true, writes: true) {
            try await $0.intentAppend(text, to: id, settings: IntentPlatform.exclusions())
        }
        return .result(dialog: "The text was added to the note.")
    }
}

struct OpenDailyNoteIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Daily Note"
    static let description = IntentDescription(
        "Opens the daily note of a day, today when you choose none, and makes it when it does not exist.")
    static let openAppWhenRun = true

    @Parameter(title: "Date", kind: .date) var date: Date?

    @MainActor func perform() async throws -> some IntentResult {
        _ = try await performNoteIntent(opensNote: true) { try await $0.intentOpenDaily(for: date) }
        return .result()
    }
}

struct OpenNoteIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Note"
    static let description = IntentDescription("Opens a note.")
    static let openAppWhenRun = true

    @Parameter(title: "Note") var note: NoteEntity

    static var parameterSummary: some ParameterSummary {
        Summary("Open \(\.$note)")
    }

    @MainActor func perform() async throws -> some IntentResult {
        guard let id = IntentNoteID(note.id) else { throw NoteIntentError(failure: .noteGone) }
        _ = try await performNoteIntent(vault: id.vault, opensNote: true) {
            try await $0.intentOpenNote(id, settings: IntentPlatform.exclusions())
        }
        return .result()
    }
}

struct NoteShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: AddTaskIntent(), phrases: ["Add a task to \(.applicationName)"], shortTitle: "Add Task",
            systemImageName: "checkmark.circle")
        AppShortcut(
            intent: AddToInboxIntent(), phrases: ["Add to the \(.applicationName) Inbox"], shortTitle: "Add to Inbox",
            systemImageName: "tray.and.arrow.down")
        AppShortcut(
            intent: NewNoteIntent(), phrases: ["New note in \(.applicationName)"], shortTitle: "New Note",
            systemImageName: "square.and.pencil")
        AppShortcut(
            intent: OpenDailyNoteIntent(), phrases: ["Open today’s note in \(.applicationName)"],
            shortTitle: "Open Today’s Note", systemImageName: "calendar")
        AppShortcut(
            intent: OpenNoteIntent(), phrases: ["Open a note in \(.applicationName)"], shortTitle: "Open Note",
            systemImageName: "doc.text")
        AppShortcut(
            intent: AppendToNoteIntent(), phrases: ["Append to a note in \(.applicationName)"],
            shortTitle: "Append to Note", systemImageName: "text.append")
        AppShortcut(
            intent: FindNotesIntent(), phrases: ["Find notes in \(.applicationName)"], shortTitle: "Find Notes",
            systemImageName: "magnifyingglass")
        AppShortcut(
            intent: TasksForTodayIntent(), phrases: ["Tasks for today in \(.applicationName)"],
            shortTitle: "Tasks for Today", systemImageName: "checklist")
        AppShortcut(
            intent: RecordHabitIntent(), phrases: ["Check a habit in \(.applicationName)"], shortTitle: "Check Habit",
            systemImageName: "checkmark.seal")
        // The tenth and last: the system takes no more of one app.
        AppShortcut(
            intent: NewJournalEntryIntent(), phrases: ["New journal entry in \(.applicationName)"],
            shortTitle: "New Journal Entry", systemImageName: "book.closed")
    }
}
