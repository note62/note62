import AppIntents
import SharedUI
import TasksKit

// The intents that return a list for the next steps of a shortcut (docs/10). They read notes, so they ask for the
// unlocked device, and they run in the background.

struct FindNotesIntent: AppIntent {
    static let title: LocalizedStringResource = "Find Notes"
    static let description = IntentDescription("Finds the notes that contain all the words and returns them.")
    static let supportedModes: IntentModes = .background
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @Parameter(title: "Text") var text: String
    @Parameter(title: "Limit", default: 10, inclusiveRange: (1, 50)) var limit: Int

    static var parameterSummary: some ParameterSummary {
        Summary("Find notes with \(\.$text)") { \.$limit }
    }

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<[NoteEntity]> {
        let notes = try await performInBackground(needsIndex: true, writes: false) {
            try await $0.intentFindNotes(text, limit: limit, settings: IntentPlatform.exclusions())
        }
        return .result(value: notes.map(NoteEntity.init))
    }
}

struct TasksForTodayIntent: AppIntent {
    static let title: LocalizedStringResource = "Tasks for Today"
    static let description = IntentDescription("Returns the open tasks due today and earlier.")
    static let supportedModes: IntentModes = .background
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<[TaskEntity]> & ProvidesDialog {
        let tasks = try await performInBackground(needsIndex: true, writes: false) {
            try await $0.intentTasksForToday(settings: IntentPlatform.exclusions())
        }
        return .result(value: tasks.map(TaskEntity.init), dialog: "Tasks for today: \(tasks.count)")
    }
}

/// A task in the result of ``TasksForTodayIntent``. It only carries values to the next steps: nothing takes a task as
/// a parameter, so a shortcut never has to find it again.
struct TaskEntity: TransientAppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Task"

    @EntityProperty(title: "Title") var title: String
    @EntityProperty(title: "Due Date") var due: Date?
    @EntityProperty(title: "Priority") var priority: TaskPriorityOption?
    @EntityProperty(title: "Tags") var tags: [String]
    @EntityProperty(title: "Note") var note: NoteEntity?

    init() {
        title = ""
        tags = []
    }

    init(_ task: IntentTask) {
        self.init()
        title = task.text
        due = task.due
        priority = task.priority.map(TaskPriorityOption.init)
        tags = task.tags
        note = NoteEntity(task.note)
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(title)", subtitle: "\(note?.title ?? "")")
    }
}

extension TaskPriorityOption {
    init(_ priority: TaskPriority) {
        switch priority {
        case .high: self = .high
        case .medium: self = .medium
        case .low: self = .low
        }
    }
}
