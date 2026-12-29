import AppIntents
import SharedUI
import TasksKit

/// The folders offered for a new note (docs/10). Like the names of notes only on the unlocked device.
struct FolderOptions: DynamicOptionsProvider {
    @MainActor func results() async throws -> [String] {
        guard IntentPlatform.isUnlocked else { return [] }
        return try await performInBackground(writes: false) {
            $0.intentFolders(settings: IntentPlatform.exclusions())
        }
    }
}

/// The templates offered for a new note.
struct TemplateOptions: DynamicOptionsProvider {
    @MainActor func results() async throws -> [String] {
        guard IntentPlatform.isUnlocked else { return [] }
        return try await performInBackground(writes: false) {
            $0.intentTemplates(settings: IntentPlatform.exclusions())
        }
    }
}

/// The priority of a task (docs/07) in Shortcuts.
enum TaskPriorityOption: String, AppEnum {
    case high, medium, low

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Priority"
    static let caseDisplayRepresentations: [TaskPriorityOption: DisplayRepresentation] = [
        .high: "High Priority", .medium: "Medium Priority", .low: "Low Priority",
    ]

    var value: TaskPriority {
        switch self {
        case .high: .high
        case .medium: .medium
        case .low: .low
        }
    }
}
