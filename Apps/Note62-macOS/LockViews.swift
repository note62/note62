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
        case .failed: String(localized: "The note could not be processed.")
        }
    }
}

// MARK: - Locked note screen

/// The middle column for a locked note: the lock, Touch ID, the password and the way back with the recovery key.
struct LockedNoteView: View {
    let session: VaultSession
    let path: String

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "lock.fill")
                .font(.system(size: 44))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(LockedNoteName.stem(VaultPath.name(of: path))).font(.title2.weight(.semibold))
            Text("This note is locked.").foregroundStyle(.secondary)
            UnlockPanel(session: session)
        }
        .padding(32)
        .frame(maxWidth: 360)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Touch ID, the password and the way back with the recovery key: the part of the locked note screen and of the
/// dialog of the ribbon that unlocks all locked notes.
struct UnlockPanel: View {
    let session: VaultSession

    init(session: VaultSession, startsWithRecovery: Bool = false) {
        self.session = session
        _showsRecovery = State(initialValue: startsWithRecovery)
    }

    @State private var password = ""
    @State private var busy = false
    @State private var error: String?
    /// A neutral hint (not an error): Touch ID has nothing stored yet.
    @State private var hint: String?
    @State private var showsRecovery = false
    @State private var phrase = ""
    @State private var newPassword = ""
    @Environment(\.chrome) private var chrome

    private var locks: VaultLockModel { session.locks }

    var body: some View {
        VStack(spacing: 14) {
            content
            if let error {
                Text(error).font(.callout).foregroundStyle(.red).multilineTextAlignment(.center)
            }
            if let hint {
                Text(hint).font(.callout).foregroundStyle(chrome.muted).multilineTextAlignment(.center)
            }
            if locks.deviceKeyStoreFailed { DeviceKeyNotice() }
        }
        .onAppear { locks.refresh() }
    }

    @ViewBuilder private var content: some View {
        if locks.state == .notConfigured {
            Text("This vault has no keys for locked notes on this device. Sync the vault or check again.")
                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
            Button("Check Again") { locks.refresh() }
        } else if locks.problem != nil {
            Text("The keys of this vault cannot be read.")
                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
            Button("Check Again") { locks.refresh() }
        } else {
            if locks.biometricsAvailable && !locks.deviceKeyStoreFailed {
                Button {
                    Task { await unlock { try await locks.unlockWithBiometrics() } }
                } label: {
                    Label("Unlock with Touch ID", systemImage: "touchid").frame(maxWidth: .infinity)
                }
                .buttonStyle(AppButtonStyle(.primary, palette: chrome))
                .disabled(busy)
            }
            SecureField("Password", text: $password)
                .textFieldStyle(.roundedBorder)
                .onSubmit { unlockWithPassword() }
                .disabled(busy)
            Button("Unlock") { unlockWithPassword() }
                .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
                .disabled(busy || password.isEmpty)
            recoverySection
        }
    }

    @ViewBuilder private var recoverySection: some View {
        DisclosureGroup("Forgot the password?", isExpanded: $showsRecovery) {
            if locks.hasRecoveryKey {
                VStack(alignment: .leading, spacing: 8) {
                    TextField("Recovery key (24 words)", text: $phrase, axis: .vertical)
                        .textFieldStyle(.roundedBorder)
                        .lineLimit(2...4)
                        .autocorrectionDisabled()
                    SecureField("New password", text: $newPassword).textFieldStyle(.roundedBorder)
                    Button("Reset Password and Unlock") {
                        let words = phrase
                        let fresh = newPassword
                        Task {
                            await unlock { try await locks.resetPassword(recoveryPhrase: words, newPassword: fresh) }
                            phrase = ""
                            newPassword = ""
                        }
                    }
                    .disabled(busy || phrase.isEmpty || newPassword.isEmpty)
                }
                .padding(.top, 6)
            } else {
                Text("No recovery key was created for this vault. Without the password the notes cannot be opened.")
                    .font(.callout).foregroundStyle(.secondary).padding(.top, 6)
            }
        }
        .padding(.top, 8)
    }

    private func unlockWithPassword() {
        guard !password.isEmpty, !busy else { return }
        let entered = password
        Task {
            await unlock { try await locks.unlock(password: entered) }
            password = ""
        }
    }

    private func unlock(_ action: () async throws -> Void) async {
        busy = true
        defer { busy = false }
        do {
            try await action()
            error = nil
            hint = nil
        } catch LockModelError.biometricsUnavailable {
            // Expected before the first unlock with the password: information, not a failure.
            error = nil
            hint = LockText.message(LockModelError.biometricsUnavailable)
        } catch {
            hint = nil
            self.error = LockText.message(error)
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
                    Delete those if they held sensitive text.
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
                    result = try await session.lockFolder(path)
                } else {
                    try await session.lockNote(path)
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
                    try await session.unlockNotePermanently(path)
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
        guard !result.failures.isEmpty else { return nil }
        let first = LockText.message(result.failures[0].reason)
        return String(localized: "\(result.failures.count) notes could not be processed. First: \(first)")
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
