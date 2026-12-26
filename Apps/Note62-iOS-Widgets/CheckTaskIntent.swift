import AppIntents
import VaultKit

/// The box of a task in the widget Today (ADR 0013): leaves the check in the mailbox of the shared container, from
/// which the app writes the note. On iOS 27 the intent will run in the app, which then takes the record over at once.
struct CheckTaskIntent: AppIntent {
    static let title: LocalizedStringResource = "Check Task"
    static let isDiscoverable = false

    @Parameter(title: "Task")
    var task: String

    init() {}

    init(task: String) {
        self.task = task
    }

    func perform() async throws -> some IntentResult {
        // A snapshot that has lost the task meanwhile (a lock, another vault) leaves nothing to check.
        guard case .success(let folder) = SharedContainer.url(),
            let check = WidgetSnapshot.read(in: folder)?.check(of: task),
            let mailbox = TaskCheckMailbox.shared()
        else { return .result() }
        try mailbox.submit(check)
        return .result()
    }
}
