import AppKit
import LockKit
import SharedUI
import SwiftUI
import ThemeKit
import VaultKit

// Locked notes in the window (docs/16): the screen of a locked note, the dialogs for locking and unlocking, and the
// automatic locking (inactivity, sleep, locked screen, closing the window).

/// What the lock dialog is about.
enum LockFlow: Identifiable, Equatable {
    case lock(path: String, isFolder: Bool)
    case unlockForGood(path: String, isFolder: Bool)
    case recoveryKey
    /// Unlocks all password protected notes of the vault (the lock in the ribbon, File menu).
    case unlockAll
    /// The way back with the recovery key (Settings): the unlock dialog with that part opened.
    case resetPassword

    var id: String {
        switch self {
        case .lock(let path, _): "lock:" + path
        case .unlockForGood(let path, _): "unlock:" + path
        case .recoveryKey: "recovery"
        case .unlockAll: "unlockAll"
        case .resetPassword: "resetPassword"
        }
    }
}

extension FocusedValues {
    @Entry var lockFlow: Binding<LockFlow?>?
}

extension EnvironmentValues {
    /// The dialog of locking and protection of the window (the bar of the note opens it).
    @Entry var lockFlowBinding: Binding<LockFlow?>?
}

/// Texts of lock failures. They never contain a password or a key.
enum LockText {
    static func message(_ error: any Error) -> String {
        switch error {
        case let error as LockModelError: message(error)
        case let error as NoteLockFailure: message(error)
        default: String(localized: "Something went wrong.")
        }
    }

    /// The vault uses the post-quantum key protection (X-Wing) of macOS 26 and newer.
    static var hybridUnsupported: String {
        String(
            localized: """
                This vault uses a newer key protection that this system cannot use. Open it on macOS or iOS 26 or newer. \
                Nothing was changed.
                """)
    }

    private static func message(_ error: LockModelError) -> String {
        switch error {
        case .notConfigured: String(localized: "This vault has no keys for locked notes yet.")
        case .alreadyConfigured:
            String(localized: "Locked notes were set up in this vault in the meantime. Unlock with that password.")
        case .orphanKeys:
            String(localized: "The vault has key files but no index of them. Nothing was created over them.")
        case .emptyPassword: String(localized: "Enter a password.")
        case .wrongPassword: String(localized: "The password is wrong.")
        case .wrongRecoveryKey, .invalidRecoveryKey:
            String(localized: "The recovery key is not valid. Check all 24 words.")
        case .noRecoveryKey: String(localized: "No recovery key was created for this vault.")
        case .notUnlocked: String(localized: "Unlock the notes first.")
        case .interrupted: String(localized: "The notes were locked while they were being unlocked. Try again.")
        case .biometricsUnavailable:
            String(localized: "Touch ID is not available for this vault yet. Unlock with the password once.")
        case .hybridUnsupported: LockText.hybridUnsupported
        case .downgradeRefused:
            String(localized: "The action would move a key to a weaker protection, so it was refused.")
        case .failed: String(localized: "The keys could not be used.")
        }
    }

    private static func message(_ error: NoteLockFailure) -> String {
        switch error {
        case .notConfigured: String(localized: "This vault has no keys for locked notes yet.")
        case .notUnlocked: String(localized: "Unlock the notes first.")
        case .notAvailable(let path): String(localized: "“\(path)” cannot be locked or unlocked.")
        case .destinationExists(let path): String(localized: "“\(path)” already exists. Nothing was replaced.")
        case .sourceChanged(let path):
            String(
                localized: """
                    The note changed while it was processed. Both files were kept; “\(path)” holds the earlier text.
                    """)
        case .conflict: String(localized: "Settle the conflict with the file on disk first.")
        case .unreadable(let path): String(localized: "“\(path)” cannot be read.")
        case .hybridUnsupported: LockText.hybridUnsupported
        case .failed: String(localized: "The note could not be processed.")
        }
    }
}

// MARK: - Dialog

/// Confirmation (and the first set-up of the password) for locking and unlocking for good, and the recovery key.
struct LockFlowSheet: View {
    let session: VaultSession
    let flow: LockFlow
    let onClose: () -> Void

    @State private var password = ""
    @State private var repeated = ""
    @State private var withRecovery = true
    @State private var busy = false
    @State private var error: String?
    @State private var recovery: RecoveryKey?
    @State private var summary: String?
    /// The lock was done and the dialog stays open only to tell about the Keychain.
    @State private var finished = false
    /// What protecting would do to the attachments of the notes (docs/16), read when the dialog opens.
    @State private var plan = AttachmentProtectionPlan()
    @State private var sharedChoice = SharedAttachmentChoice.copy

    @Environment(\.chrome) private var chrome
    private var locks: VaultLockModel { session.locks }
    private var needsSetUp: Bool {
        if case .lock = flow { return locks.state == .notConfigured }
        return false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if isUnlockAll {
                unlockAll
            } else if let recovery {
                RecoveryKeyView(key: recovery, summary: summary, onDone: onClose)
            } else {
                form
            }
            if locks.deviceKeyStoreFailed, !isUnlockAll { DeviceKeyNotice() }
        }
        .padding(24)
        .frame(width: 440)
        .task { await loadPlan() }
    }

    /// The first names of a list, for a sentence.
    private static func names(_ paths: [String]) -> String {
        paths.prefix(3).map { VaultPath.name(of: $0) }.joined(separator: ", ")
    }

    private func loadPlan() async {
        guard case .lock(let path, let isFolder) = flow else { return }
        plan =
            isFolder
            ? await session.attachmentPlan(forLockingFolder: path) : await session.attachmentPlan(forLocking: [path])
    }

    @State private var needsSetUpWasShown = false

    private var startsWithRecovery: Bool {
        if case .resetPassword = flow { return true }
        return false
    }

    private var isUnlockAll: Bool {
        switch flow {
        case .unlockAll, .resetPassword: return true
        default: return false
        }
    }

    @ViewBuilder private var unlockAll: some View {
        Text(title).font(.headline)
        Text("Touch ID or the password unlocks all password protected notes of this vault until they lock again.")
            .fixedSize(horizontal: false, vertical: true)
        UnlockPanel(session: session, startsWithRecovery: startsWithRecovery)
        HStack {
            Spacer()
            Button("Cancel", role: .cancel) { onClose() }
                .keyboardShortcut(.cancelAction)
                .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
        }
        .onChange(of: locks.state) { _, state in if state == .unlocked { onClose() } }
    }

    @ViewBuilder private var form: some View {
        Text(title).font(.headline)
        Text(message).fixedSize(horizontal: false, vertical: true)
        if case .lock = flow { attachmentSection }
        if needsSetUp {
            Text(
                """
                Choose a password for the locked notes of this vault. It is not stored anywhere. \
                Without it and without the recovery key, locked notes are lost for good.
                """
            )
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            SecureField("Password", text: $password).textFieldStyle(.roundedBorder)
            SecureField("Repeat the password", text: $repeated).textFieldStyle(.roundedBorder)
            Toggle("Create a recovery key (24 words)", isOn: $withRecovery)
        }
        if let summary {
            Text(summary).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        if let error {
            Text(error).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
        }
        HStack {
            Spacer()
            Button(summary == nil && !finished ? "Cancel" : "Done", role: .cancel) { onClose() }
                .keyboardShortcut(.cancelAction)
                .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
            if summary == nil && !finished {
                Button(actionTitle) { Task { await perform() } }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(AppButtonStyle(.primary, palette: chrome))
                    .disabled(busy || (needsSetUp && (password.isEmpty || password != repeated)))
            }
        }
    }

    /// What happens to the attachments: encrypted with the note, shared ones asked about, too big ones named.
    @ViewBuilder private var attachmentSection: some View {
        if !plan.exclusive.isEmpty {
            Text("Attachments used only by these notes (\(plan.exclusive.count)) are encrypted together with them.")
                .font(.callout).fixedSize(horizontal: false, vertical: true)
        }
        if !plan.shared.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text(
                    "Attachments used by other notes too (\(plan.shared.count)): \(Self.names(plan.shared.map(\.path)))"
                )
                .font(.callout).fixedSize(horizontal: false, vertical: true)
                Picker("Shared attachments", selection: $sharedChoice) {
                    Text("Encrypt a copy for the protected notes").tag(SharedAttachmentChoice.copy)
                    Text("Keep them readable").tag(SharedAttachmentChoice.keepReadable)
                }
                .pickerStyle(.radioGroup)
                .labelsHidden()
            }
        }
        if !plan.tooLarge.isEmpty {
            Text("These attachments are over 50 MB and stay readable: \(Self.names(plan.tooLarge))")
                .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var title: String {
        switch flow {
        case .lock(let path, let isFolder):
            if isFolder {
                return String(localized: "Protect the folder “\(VaultPath.name(of: path))” with a password?")
            }
            return String(localized: "Protect “\(LockedNoteName.stem(VaultPath.name(of: path)))” with a password?")
        case .unlockForGood(let path, let isFolder):
            if isFolder {
                return String(localized: "Remove the password protection of the folder “\(VaultPath.name(of: path))”?")
            }
            return String(
                localized: "Remove the password protection of “\(LockedNoteName.stem(VaultPath.name(of: path)))”?")
        case .recoveryKey: return String(localized: "Create a recovery key")
        case .unlockAll: return String(localized: "Unlock all password protected notes")
        case .resetPassword: return String(localized: "Reset the password with the recovery key")
        }
    }

    private var message: String {
        switch flow {
        case .lock:
            String(
                localized: """
                    The text is encrypted and the plain file is removed from the vault. Copies outside Note62 stay: \
                    backups, file versions of a server, the history of a synchronization. \
                    Delete those if they held sensitive text. A saved conversation with the agent that held the text \
                    of this note is encrypted too and opens only while the notes are unlocked. The records an agent \
                    program keeps on its own and what an API provider received are out of the reach of Note62.
                    """)
        case .unlockForGood:
            String(localized: "The notes are decrypted and stored as plain Markdown files again.")
        case .unlockAll, .resetPassword: ""
        case .recoveryKey:
            String(
                localized: """
                    A recovery key opens the locked notes when you forget the password. It replaces an earlier one. \
                    Keep it somewhere safe and offline.
                    """)
        }
    }

    private var actionTitle: String {
        switch flow {
        case .lock: String(localized: "Protect")
        case .unlockForGood: String(localized: "Remove Protection")
        case .recoveryKey: String(localized: "Create")
        case .unlockAll, .resetPassword: String(localized: "Unlock")
        }
    }

    private func perform() async {
        busy = true
        defer { busy = false }
        error = nil
        do {
            switch flow {
            case .lock(let path, let isFolder):
                var created: RecoveryKey?
                needsSetUpWasShown = needsSetUp
                if needsSetUp {
                    created = try await locks.setUp(password: password, withRecovery: withRecovery)
                    password = ""
                    repeated = ""
                }
                var result = FolderLockResult()
                if isFolder {
                    result = try await session.lockFolder(path, sharedAttachments: sharedChoice)
                } else {
                    result.attachments = try await session.lockNote(path, sharedAttachments: sharedChoice)
                }
                summary = Self.summary(result)
                recovery = created
                if created == nil && summary == nil {
                    // After the set-up the dialog tells that Touch ID is not available, instead of closing silently.
                    if locks.deviceKeyStoreFailed && needsSetUpWasShown { finished = true } else { onClose() }
                }
            case .unlockForGood(let path, let isFolder):
                var result = FolderLockResult()
                if isFolder {
                    result = try await session.unlockFolderPermanently(path)
                } else {
                    result.attachments = try await session.unlockNotePermanently(path)
                }
                summary = Self.summary(result)
                if summary == nil { onClose() }
            case .recoveryKey:
                recovery = try locks.addRecoveryKey()
            case .unlockAll, .resetPassword:
                break
            }
        } catch {
            self.error = LockText.message(error)
        }
    }

    /// What went wrong in a folder, `nil` when all went well.
    private static func summary(_ result: FolderLockResult) -> String? {
        var lines: [String] = []
        if !result.failures.isEmpty {
            let first = LockText.message(result.failures[0].reason)
            lines.append(String(localized: "\(result.failures.count) notes could not be processed. First: \(first)"))
        }
        if let issue = result.attachments.issues.first {
            let count = result.attachments.issues.count
            let first = VaultPath.name(of: issue.path)
            lines.append(
                String(
                    localized: "Attachments that could not be processed stay as they were (\(count)). First: \(first)"))
        }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }
}

/// Why Touch ID is not offered: the key could not be stored in the Keychain (for example a build without the
/// Keychain entitlement). The password still unlocks.
struct DeviceKeyNotice: View {
    @Environment(\.chrome) private var chrome

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle")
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
            Spacer()
            Button("I Have Saved It", action: onDone).keyboardShortcut(.defaultAction)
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
                session.lockNotes()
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
                "Some notes are not protected",
                isPresented: Binding(
                    get: { !session.unprotectedMovedNotes.isEmpty },
                    set: { if !$0 { session.unprotectedMovedNotes = [] } })
            ) {
                Button("OK") {}
            } message: {
                let names = session.unprotectedMovedNotes.joined(separator: ", ")
                Text(
                    """
                    These notes were moved into a protected folder but could not be encrypted, \
                    so they are plain files: \(names)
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
