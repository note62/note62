import AppKit
import LockKit
import SharedUI
import SwiftUI
import ThemeKit
import VaultKit

// Locked notes in the window (docs/16): the screen of a locked note, the dialogs for locking and unlocking, and the
// automatic locking (inactivity, sleep, locked screen, closing the window).

extension FocusedValues {
    @Entry var lockFlow: Binding<LockFlow?>?
}

extension EnvironmentValues {
    /// The dialog of locking and protection of the window (the bar of the note opens it).
    @Entry var lockFlowBinding: Binding<LockFlow?>?
}

// MARK: - Dialog

/// Confirmation (and the first set-up of the password) for locking and unlocking for good, and the recovery key.
struct LockFlowSheet: View {
    let session: VaultSession
    let onClose: () -> Void

    @State private var model: LockFlowModel
    @Environment(\.chrome) private var chrome
    private var locks: VaultLockModel { session.locks }

    init(session: VaultSession, flow: LockFlow, onClose: @escaping () -> Void) {
        self.session = session
        self.onClose = onClose
        _model = State(initialValue: LockFlowModel(session: session, flow: flow))
    }

    var body: some View {
        Group {
            if model.isUnlockAll {
                unlockAll
            } else {
                LockFlowForm(model: model, palette: chrome, onClose: onClose) {
                    AppPopup(
                        options: [
                            (SharedAttachmentChoice.copy, Text("Encrypt a copy for the protected notes")),
                            (SharedAttachmentChoice.keepReadable, Text("Keep them readable")),
                        ], selection: $model.sharedChoice)
                }
            }
        }
        .task { await model.loadPlan() }
        .onDisappear { model.answerHistoryLoss(.cancel) }
    }

    private var unlockAll: some View {
        SheetLayout(title: Text(model.title)) {
            Text("Touch ID or the password unlocks all password protected notes of this vault until they lock again.")
                .fixedSize(horizontal: false, vertical: true)
            // The opened way back with the recovery key makes the panel tall, so it scrolls as a whole.
            UnlockPanel(session: session, startsWithRecovery: model.startsWithRecovery)
        } controls: {
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { onClose() }
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
            }
        }
        .onChange(of: locks.state) { _, state in if state == .unlocked { onClose() } }
    }
}

extension View {
    func lockDialogs(session: VaultSession, flow: Binding<LockFlow?>) -> some View {
        sheet(item: flow) { item in
            LockFlowSheet(session: session, flow: item) { flow.wrappedValue = nil }
        }
    }

    func lockLifecycle(session: VaultSession) -> some View {
        modifier(LockLifecycle(session: session))
    }
}

// MARK: - Automatic locking

/// The locking triggers of the Mac (docs/16): inactivity, sleep, a locked screen, closing the window.
private struct LockLifecycle: ViewModifier {
    let session: VaultSession
    @AppStorage(LockServices.idleMinutesKey) private var idleMinutes = 5
    @State private var monitor = ActivityMonitor()

    private static func notifications(_ name: Notification.Name) -> NotificationCenter.Publisher {
        NSWorkspace.shared.notificationCenter.publisher(for: name)
    }

    private static var screenLocked: NotificationCenter.Publisher {
        DistributedNotificationCenter.default().publisher(for: Notification.Name("com.apple.screenIsLocked"))
    }

    func body(content: Content) -> some View {
        content
            .onAppear { monitor.start { session.locks.noteActivity() } }
            .onDisappear {
                monitor.stop()
                session.lockNotesOfClosingWindow()
            }
            .onChange(of: idleMinutes, initial: true) {
                session.locks.idleTimeout = TimeInterval(max(0, idleMinutes) * 60)
            }
            .task {
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(5))
                    session.locks.tick()
                }
            }
            .onReceive(Self.notifications(NSWorkspace.willSleepNotification)) { _ in session.lockNotes() }
            .onReceive(Self.notifications(NSWorkspace.screensDidSleepNotification)) { _ in session.lockNotes() }
            .onReceive(Self.screenLocked) { _ in session.lockNotes() }
            .journalLockAlert(session: session)
            .lockKeyReplacedAlert(session: session)
            .alert(
                "The notes could not be locked",
                isPresented: Binding(
                    get: { session.locks.lockBlocked }, set: { if !$0 { session.locks.dismissLockBlocked() } })
            ) {
                Button("OK") {}
            } message: {
                Text("The open note could not be saved, so it stays open. Fix the problem and lock again with ⌘L.")
            }
            .alert(
                "Nothing was written",
                isPresented: Binding(
                    get: { session.writeRefusal != nil }, set: { if !$0 { session.writeRefusal = nil } }),
                presenting: session.writeRefusal
            ) { _ in
                Button("OK") {}
            } message: {
                Text($0)
            }
            .alert(
                "Some folders are not protected",
                isPresented: Binding(
                    get: { !session.unmarkedFolders.isEmpty },
                    set: { if !$0 { session.unmarkedFolders = [] } })
            ) {
                Button("OK") {}
            } message: {
                let names = session.unmarkedFolders.joined(separator: ", ")
                Text(
                    """
                    The protection of these folders could not be moved with them, so new notes in them are not \
                    protected: \(names)
                    """)
            }
            .alert(
                "Some files are not protected",
                isPresented: Binding(
                    get: { !session.unprotectedMovedNotes.isEmpty },
                    set: { if !$0 { session.unprotectedMovedNotes = [] } })
            ) {
                Button("OK") {}
            } message: {
                let names = session.unprotectedMovedNotes.joined(separator: ", ")
                Text(
                    """
                    These were moved into a protected folder but are not encrypted (they could not be, or \
                    notes outside the folder use them): \(names)
                    """)
            }
    }
}

/// Key presses, clicks and scrolling in the app postpone the automatic locking.
@MainActor
private final class ActivityMonitor {
    private var token: Any?

    func start(_ action: @escaping @MainActor () -> Void) {
        guard token == nil else { return }
        let events: NSEvent.EventTypeMask = [.keyDown, .leftMouseDown, .rightMouseDown, .scrollWheel]
        token = NSEvent.addLocalMonitorForEvents(matching: events) { event in
            MainActor.assumeIsolated { action() }
            return event
        }
    }

    func stop() {
        if let token { NSEvent.removeMonitor(token) }
        token = nil
    }
}
