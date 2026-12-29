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
        VStack(alignment: .leading, spacing: 14) {
            if model.isUnlockAll {
                unlockAll
            } else if let recovery = model.recovery, model.historyLoss == nil {
                RecoveryKeyView(key: recovery, summary: model.summary, onDone: onClose)
            } else {
                form
            }
            if locks.deviceKeyStoreFailed, !model.isUnlockAll { DeviceKeyNotice() }
        }
        .padding(24)
        .frame(width: 440)
        .task { await model.loadPlan() }
        .onDisappear { model.answerHistoryLoss(.cancel) }
    }

    @ViewBuilder private var unlockAll: some View {
        Text(model.title).font(.headline)
        Text("Touch ID or the password unlocks all password protected notes of this vault until they lock again.")
            .fixedSize(horizontal: false, vertical: true)
        UnlockPanel(session: session, startsWithRecovery: model.startsWithRecovery)
        HStack {
            Spacer()
            Button("Cancel", role: .cancel) { onClose() }
                .keyboardShortcut(.cancelAction)
                .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
        }
        .onChange(of: locks.state) { _, state in if state == .unlocked { onClose() } }
    }

    @ViewBuilder private var form: some View {
        @Bindable var model = model
        Text(model.title).font(.headline)
        Text(model.message).fixedSize(horizontal: false, vertical: true)
        if case .lock = model.flow { attachmentSection }
        if model.needsSetUp {
            Text(
                """
                Choose a password for the locked notes of this vault. It is not stored anywhere. \
                Without it and without the recovery key, locked notes are lost for good.
                """
            )
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            SecureField("Password", text: $model.password).textFieldStyle(.roundedBorder)
            SecureField("Repeat the password", text: $model.repeated).textFieldStyle(.roundedBorder)
            Toggle("Create a recovery key (24 words)", isOn: $model.withRecovery)
        }
        if let summary = model.summary {
            Text(summary).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        if let notice = model.orphanNotice {
            Text(notice).font(.callout).fixedSize(horizontal: false, vertical: true)
        }
        if let error = model.error {
            Text(error).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
        }
        HistoryLossPrompt(model: model)
        if model.historyLoss == nil {
            HStack {
                Spacer()
                Button(model.isDone ? "Done" : "Cancel", role: .cancel) { onClose() }
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
                if !model.orphans.isEmpty {
                    Button("Remove Attachment Protection") { Task { await model.releaseOrphans() } }
                        .buttonStyle(AppButtonStyle(.primary, palette: chrome))
                        .disabled(model.busy)
                }
                if !model.isDone {
                    Button(model.actionTitle) {
                        Task { if await model.perform() { onClose() } }
                    }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(AppButtonStyle(.primary, palette: chrome))
                    .disabled(!model.canPerform)
                }
            }
        }
    }

    /// The first names of a list, for a sentence.
    private static func names(_ paths: [String]) -> String {
        paths.prefix(3).map { VaultPath.name(of: $0) }.joined(separator: ", ")
    }

    /// What happens to the attachments: encrypted with the note, shared ones asked about, too big ones named.
    @ViewBuilder private var attachmentSection: some View {
        @Bindable var model = model
        // A folder says how much is encrypted and which files are not; a note says it about its attachments.
        ForEach(model.folderNotices, id: \.self) { notice in
            Text(notice).font(.callout).fixedSize(horizontal: false, vertical: true)
        }
        if model.folderScope == nil, !model.plan.exclusive.isEmpty {
            Text(
                "Attachments used only by these notes (\(model.plan.exclusive.count)) are encrypted together with them."
            )
            .font(.callout).fixedSize(horizontal: false, vertical: true)
        }
        if !model.plan.shared.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text(
                    "Attachments used by other notes too (\(model.plan.shared.count)): \(Self.names(model.plan.shared.map(\.path)))"
                )
                .font(.callout).fixedSize(horizontal: false, vertical: true)
                AppPopup(
                    options: [
                        (SharedAttachmentChoice.copy, Text("Encrypt a copy for the protected notes")),
                        (SharedAttachmentChoice.keepReadable, Text("Keep them readable")),
                    ], selection: $model.sharedChoice
                )
                .accessibilityLabel("Shared attachments")
            }
        }
        if model.folderScope == nil, !model.plan.tooLarge.isEmpty {
            Text("These attachments are over 50 MB and stay readable: \(Self.names(model.plan.tooLarge))")
                .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Why Touch ID is not offered: the key could not be stored in the Keychain (for example a build without the
/// Keychain entitlement). The password still unlocks.
struct DeviceKeyNotice: View {
    @Environment(\.chrome) private var chrome

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            AppIconView(.alert)
                .foregroundStyle(chrome.muted)
                .accessibilityHidden(true)
            Text(
                """
                Touch ID is not available: the key could not be stored in the Keychain on this Mac. \
                Unlock the notes with the password.
                """
            )
            .font(.callout)
            .foregroundStyle(chrome.muted)
            .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

/// The 24 words, shown once.
private struct RecoveryKeyView: View {
    let key: RecoveryKey
    let summary: String?
    let onDone: () -> Void
    @Environment(\.chrome) private var chrome

    var body: some View {
        Text("Your recovery key").font(.headline)
        Text("Write these 24 words down in this order and keep them safe. They are not shown again.")
            .fixedSize(horizontal: false, vertical: true)
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .leading), count: 3), spacing: 6) {
            ForEach(Array(key.words.enumerated()), id: \.offset) { index, word in
                Text("\(index + 1). \(word)").font(.body.monospaced()).textSelection(.enabled)
            }
        }
        .padding(10)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
        if let summary {
            Text(summary).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        HStack {
            Button("Copy") { copy() }
                .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
            Spacer()
            Button("I Have Saved It", action: onDone)
                .keyboardShortcut(.defaultAction)
                .buttonStyle(AppButtonStyle(.primary, palette: chrome))
        }
    }

    /// The pasteboard is emptied after two minutes (when nothing else was copied meanwhile).
    private func copy() {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(key.phrase, forType: .string)
        let count = pasteboard.changeCount
        DispatchQueue.main.asyncAfter(deadline: .now() + 120) {
            if NSPasteboard.general.changeCount == count { NSPasteboard.general.clearContents() }
        }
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
