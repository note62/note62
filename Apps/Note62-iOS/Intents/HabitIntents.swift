import AppIntents
import SharedUI
import TasksKit
import UIKit

/// A habit as Shortcuts and Siri know it (docs/10): a note, so with the identifier of one.
struct HabitEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Habit"
    static let defaultQuery = HabitEntityQuery()

    /// ``IntentNoteID`` as text.
    let id: String
    let name: String

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

/// Finds habits for a parameter. Their names are for the unlocked device only, like those of notes.
struct HabitEntityQuery: EntityStringQuery {
    @MainActor func entities(for identifiers: [String]) async throws -> [HabitEntity] {
        guard UIApplication.shared.isProtectedDataAvailable else {
            return identifiers.map { HabitEntity(id: $0, name: String(localized: "Habit")) }
        }
        let ids = identifiers.compactMap(IntentNoteID.init)
        var found: [String: HabitEntity] = [:]
        for vault in Set(ids.map(\.vault)) {
            let wanted = ids.filter { $0.vault == vault }
            do {
                let habits = try await performInBackground(vault: vault, needsIndex: true, writes: false) {
                    await $0.intentHabits(with: wanted, settings: SpotlightService.settings())
                }
                for habit in habits { found[habit.id.string] = HabitEntity(id: habit.id.string, name: habit.title) }
            } catch let error as NoteIntentError where error.failure == .noVault {
                continue
            }
        }
        return identifiers.compactMap { found[$0] }
    }

    @MainActor func entities(matching string: String) async throws -> [HabitEntity] {
        guard UIApplication.shared.isProtectedDataAvailable else { return [] }
        return try await performInBackground(needsIndex: true, writes: false) {
            await $0.intentHabits(matching: string, settings: SpotlightService.settings())
                .map { HabitEntity(id: $0.id.string, name: $0.title) }
        }
    }

    @MainActor func suggestedEntities() async throws -> [HabitEntity] {
        try await entities(matching: "")
    }
}

struct RecordHabitIntent: AppIntent {
    static let title: LocalizedStringResource = "Check Habit"
    static let description = IntentDescription(
        "Checks a habit for a day, today when you choose none. A habit with values in its record asks for one.")
    static let supportedModes: IntentModes = .background
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @Parameter(title: "Habit") var habit: HabitEntity
    @Parameter(title: "Date", kind: .date) var date: Date?
    @Parameter(title: "Value") var value: String?

    static var parameterSummary: some ParameterSummary {
        Summary("Check \(\.$habit)") {
            \.$date
            \.$value
        }
    }

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let id = IntentNoteID(habit.id) else { throw NoteIntentError(failure: .noteGone) }
        let day = date.flatMap { TaskDate($0, in: .current) }
        var text = value ?? ""
        if value == nil {
            let asks = try await performInBackground(vault: id.vault, needsIndex: true, writes: false) {
                try await $0.intentHabitTakesValue(id, on: day, settings: SpotlightService.settings())
            }
            if asks { text = try await $value.requestValue("What should be recorded?") }
        }
        let written = text
        _ = try await performInBackground(vault: id.vault, needsIndex: true, writes: true) {
            try await $0.intentCheckHabit(id, on: day, value: written, settings: SpotlightService.settings())
        }
        return .result(dialog: "The habit was checked.")
    }
}
