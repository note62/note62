import AppIntents
import VaultKit
import WidgetKit

/// The box of a task in the widget Today (ADR 0013): leaves the check in the mailbox of the shared container, from
/// which the app writes the note. Compiled into the app and the widgets: from iOS 27 the system runs it in the app,
/// in the background, which takes the record over at once; on iOS 26 it runs in the widget extension and the record
/// waits for the app.
struct CheckTaskIntent: AppIntent {
    static let title: LocalizedStringResource = "Check Task"
    static let isDiscoverable = false
    // The SDK of iOS 27 comes with Swift 6.4. Built with an older Xcode, the box works as on iOS 26.
    #if compiler(>=6.4)
    @available(iOS 27.0, *)
    static var allowedExecutionTargets: IntentExecutionTargets { .main }
    #endif

    /// Set by the app at its start; the widget extension has none. Takes the records of a vault into its notes.
    @MainActor static var takeOver: (@MainActor (UUID) async -> Void)?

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

    @MainActor
    func perform() async throws -> some IntentResult {
        // A snapshot that has lost or changed the task meanwhile (an edit, a lock, another vault) leaves nothing to
        // check; the reload of the widget shows the task as it is.
        guard case .success(let folder) = SharedContainer.url(), let shown = UUID(uuidString: vault),
            let check = WidgetSnapshot.read(in: folder)?.check(of: task, vault: shown, source: source),
            let mailbox = TaskCheckMailbox.shared()
        else { return .result() }
        // The record first: whatever happens to the app now, the check is not lost.
        try mailbox.submit(check)
        await Self.takeOver?(shown)
        // The system reloads the widget that was tapped only; the lock screen counts the same tasks.
        WidgetCenter.shared.reloadTimelines(ofKind: WidgetSnapshot.lockScreenKind)
        return .result()
    }
}

/// The box of a habit in the widget Habits (ADR 0013): the same record as of a task, with the day of the tap instead
/// of a line.
struct CheckHabitIntent: AppIntent {
    static let title: LocalizedStringResource = "Check Habit"
    static let isDiscoverable = false
    // As for the task: only an Xcode with the SDK of iOS 27 knows the targets.
    #if compiler(>=6.4)
    @available(iOS 27.0, *)
    static var allowedExecutionTargets: IntentExecutionTargets { .main }
    #endif

    @Parameter(title: "Habit")
    var habit: String

    // The stable ID of the habit the box showed, nil for a note without one: another note may be at the path now.
    @Parameter(title: "Habit")
    var note: String?

    @Parameter(title: "Vault")
    var vault: String

    init() {}

    init(habit: String, note: String?, vault: UUID) {
        self.habit = habit
        self.note = note
        self.vault = vault.uuidString
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        guard case .success(let folder) = SharedContainer.url(), let shown = UUID(uuidString: vault),
            let check = WidgetSnapshot.read(in: folder)?.habitCheck(
                of: habit, note: note, vault: shown, now: Date(), calendar: .current),
            let mailbox = TaskCheckMailbox.shared()
        else { return .result() }
        try mailbox.submit(check)
        await CheckTaskIntent.takeOver?(shown)
        return .result()
    }
}
