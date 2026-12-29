import SharedUI
import SwiftUI
import VaultKit

/// Writes what was checked in the widget into the notes (docs/10, ADR 0013): at the start, when a window becomes
/// active, when the mailbox changes and in the background refresh. One intake for all the windows, so a record is
/// never written by two of them.
@MainActor
enum TaskCheckTakeover {
    private static let mailbox = TaskCheckMailbox.shared()
    /// What was written is sent by the run that wrote it, whoever asked for that run.
    private static let intake = mailbox.map {
        TaskCheckIntake(mailbox: $0) { await TaskNotifications.service.sendWritten($0) }
    }
    private static var watch: TaskCheckMailbox.Watch?
    /// Nothing in the mailbox changes when a note that was asked for is downloaded.
    private static var retry: Task<Void, Never>?
    /// The vault of the window that was active last.
    private static weak var session: VaultSession?

    /// The intent of the box ran in the app (iOS 27): the records of the vault `vaultID` are written at once, also
    /// without a window, and sent. What cannot be written now stays for the next run.
    static func takeOver(vault vaultID: UUID) async {
        await TaskNotifications.service.withVault(vaultID) { session in
            guard let intake else { return }
            let result = await intake.drain(into: session)
            TaskCheckNotice.shared.add(result.refused)
            if !result.refused.isEmpty {
                await WidgetSnapshots.shared.updateInBackground(session: session)
            }
        }
    }

    /// Takes the records into `session`. A session still scanning its vault is left alone; the window calls again
    /// when the scan is done.
    /// - Returns: why checks were not written, for the window to say it.
    @discardableResult
    static func run(_ session: VaultSession?) async -> [TaskCheckIntake.Refusal] {
        guard let session, !session.isStopped, !session.isLoading, let intake, let mailbox else { return [] }
        self.session = session
        if watch == nil {
            watch = mailbox.watch {
                Task { @MainActor in
                    let refused = await TaskCheckTakeover.run(TaskCheckTakeover.session)
                    TaskCheckNotice.shared.add(refused)
                }
            }
        }
        let result = await intake.drain(into: session)
        retry?.cancel()
        retry =
            !result.awaitsDownload
            ? nil
            : Task {
                try? await Task.sleep(for: .seconds(20))
                guard !Task.isCancelled else { return }
                retry = nil
                TaskCheckNotice.shared.add(await run(TaskCheckTakeover.session))
            }
        // The widget shows what the note says now, also a task that was not written.
        if result.written > 0 || !result.refused.isEmpty {
            await WidgetSnapshots.shared.updateInBackground(session: session)
        }
        return result.refused
    }
}

/// The checks that were not written and have not been said yet. A background run leaves them for the next window.
@MainActor
@Observable
final class TaskCheckNotice {
    static let shared = TaskCheckNotice()

    private(set) var refused: [TaskCheckIntake.Refusal] = []

    func add(_ new: [TaskCheckIntake.Refusal]) {
        refused += new
    }

    func clear() {
        refused = []
    }
}

/// The takeover of a window (see ``TaskCheckTakeover``) and the message about checks that were not written.
struct TaskCheckTakeoverModifier: ViewModifier {
    let model: AppModel
    @Environment(\.scenePhase) private var scenePhase

    private var notice: TaskCheckNotice { .shared }

    func body(content: Content) -> some View {
        content
            .task(id: LoadedSession(model.session)) { await take() }
            .onChange(of: scenePhase) {
                if scenePhase == .active {
                    Task { await take() }
                }
            }
            .alert(
                "Not Checked",
                isPresented: Binding(
                    get: { scenePhase == .active && !notice.refused.isEmpty },
                    set: { if !$0 { notice.clear() } })
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                if notice.refused.contains(.locked) {
                    Text("A task checked in the widget was not written: its note is protected with a password now.")
                } else if notice.refused.contains(.habitLocked) {
                    Text("A habit checked in the widget was not written: its note is protected with a password now.")
                } else if notice.refused.contains(.habitChanged) {
                    Text("A habit checked in the widget was not written: the habit has changed in the meantime.")
                } else {
                    Text("A task checked in the widget was not written: the task has changed in the meantime.")
                }
            }
    }

    private func take() async {
        notice.add(await TaskCheckTakeover.run(model.session))
    }
}
