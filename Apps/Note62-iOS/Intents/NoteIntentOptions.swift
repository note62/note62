import AppIntents
import SharedUI
import TasksKit
import UIKit

/// The folders offered for a new note (docs/10). Like the names of notes only on the unlocked device.
struct FolderOptions: DynamicOptionsProvider {
    @MainActor func results() async throws -> [String] {
        guard UIApplication.shared.isProtectedDataAvailable else { return [] }
        return try await performInBackground(writes: false) {
            $0.intentFolders(settings: SpotlightService.settings())
        }
    }
}

/// The templates offered for a new note.
struct TemplateOptions: DynamicOptionsProvider {
    @MainActor func results() async throws -> [String] {
        guard UIApplication.shared.isProtectedDataAvailable else { return [] }
        return try await performInBackground(writes: false) {
            $0.intentTemplates(settings: SpotlightService.settings())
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
