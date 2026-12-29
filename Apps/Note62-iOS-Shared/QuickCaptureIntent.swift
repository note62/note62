import AppIntents

/// What a control in Control Center, on the Lock Screen or of the Action button opens (docs/10): the app in a new note
/// or with the sheet of a new task. An `OpenIntent`, compiled into the app and the widgets: only then does the system
/// bring the app to the front and run it there.
struct QuickCaptureIntent: OpenIntent {
    enum Target: String, AppEnum {
        case newNote, newTask

        static let typeDisplayRepresentation: TypeDisplayRepresentation = "Quick Capture"
        static let caseDisplayRepresentations: [Target: DisplayRepresentation] = [
            .newNote: "New Note", .newTask: "New Task",
        ]
    }

    static let title: LocalizedStringResource = "Quick Capture"
    /// Only the action of a control: Shortcuts and Siri have New Note and Add Task.
    static let isDiscoverable = false

    @Parameter(title: "Action") var target: Target

    /// Set by the app at its start; the widgets never run the intent.
    @MainActor static var run: (@MainActor (Target) -> Void)?

    init() {}

    init(_ target: Target) {
        self.target = target
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        Self.run?(target)
        return .result()
    }
}
