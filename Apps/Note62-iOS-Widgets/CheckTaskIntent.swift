import AppIntents
import VaultKit

/// The box of a task in the widget Today (ADR 0013): leaves the check in the mailbox of the shared container, from
/// which the app writes the note. On iOS 27 the intent will run in the app, which then takes the record over at once.
struct CheckTaskIntent: AppIntent {
    static let title: LocalizedStringResource = "Check Task"
    static let isDiscoverable = false

    // The task as the widget showed it: a newer snapshot must not stand in for it.
    @Parameter(title: "Task")
    var task: String

    @Parameter(title: "Vault")
    var vault: String

    @Parameter(title: "Line")
    var source: String

    init() {}

    init(task: String, vault: UUID, source: String) {
        self.task = task
        self.vault = vault.uuidString
        self.source = source
    }

    func perform() async throws -> some IntentResult {
        // A snapshot that has lost or changed the task meanwhile (an edit, a lock, another vault) leaves nothing to
        // check; the reload of the widget shows the task as it is.
        guard case .success(let folder) = SharedContainer.url(), let shown = UUID(uuidString: vault),
            let check = WidgetSnapshot.read(in: folder)?.check(of: task, vault: shown, source: source),
            let mailbox = TaskCheckMailbox.shared()
        else { return .result() }
        try mailbox.submit(check)
        return .result()
    }
}
