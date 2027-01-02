import LockKit
import SharedUI
import SwiftUI
import ThemeKit
import VaultKit

// Locked notes on the iPhone and iPad (docs/16): the screen of a locked note, the panel that unlocks with Face ID or
// the password, and the dialog for protecting and unprotecting. The state and the actions are the models of SharedUI,
// the same as on the Mac; these views only draw them.

// MARK: - Locked note screen

/// The note column for a locked note: the lock, the name, Face ID, the password and the recovery key.
struct LockedNoteScreen: View {
    let session: VaultSession
    let path: String
    @Environment(\.themePalette) private var palette
    /// Behind the list of the phone nothing asks for Face ID: it would open the journal that was just left.
    @Environment(\.isFrontPage) private var isFrontPage

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                AppIconView(.lock, size: 48.5)
                    .foregroundStyle(palette.muted)
                    .accessibilityHidden(true)
                Text(verbatim: LockedNoteName.stem(VaultPath.name(of: path))).font(.title2.weight(.semibold))
                Text("This note is locked.").foregroundStyle(palette.muted)
                UnlockPanelView(session: session, path: path, asksAtOnce: isFrontPage)
            }
            .padding(24)
            .frame(maxWidth: 380)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(palette.background)
    }
}

/// Face ID, and after a tap on the link the password and the way back with the recovery key: the part of the locked
/// note screen and of the dialog that unlocks all locked notes.
struct UnlockPanelView: View {
    let session: VaultSession
    private let asksAtOnce: Bool
    @State private var model: UnlockPanelModel
    @FocusState private var passwordFocused: Bool
    @Environment(\.themePalette) private var palette

    /// `path`: the locked content the panel stands for; `nil` unlocks the notes and opens no journal.
    /// `asksAtOnce`: Face ID comes without a tap.
    init(session: VaultSession, path: String? = nil, startsWithRecovery: Bool = false, asksAtOnce: Bool = true) {
        self.session = session
        self.asksAtOnce = asksAtOnce
        _model = State(
            initialValue: UnlockPanelModel(
                session: session, path: path, startsWithRecovery: startsWithRecovery))
    }

    private var locks: VaultLockModel { session.locks }

    var body: some View {
        VStack(spacing: 14) {
            content
            if let error = model.error {
                Text(error).font(.callout).foregroundStyle(.stateDanger).multilineTextAlignment(.center)
            }
            if let hint = model.hint {
                Text(hint).font(.callout).foregroundStyle(palette.muted).multilineTextAlignment(.center)
            }
            if locks.deviceKeyStoreFailed { DeviceKeyNotice() }
        }
        .onAppear { locks.refresh() }
        // Face ID is asked for at once when the screen comes up, as the system apps do, but not in the flow of the
        // recovery key. After a failure the hint says why, and the password is one tap away.
        .task(id: asksAtOnce) { await model.comeUp(asksAtOnce: asksAtOnce) }
    }

    @ViewBuilder private var content: some View {
        @Bindable var model = model
        if locks.state == .notConfigured {
            Text("This vault has no keys for locked notes on this device. Sync the vault or check again.")
                .font(.callout).foregroundStyle(palette.muted).multilineTextAlignment(.center)
            ActionButton(title: "Check Again") { locks.refresh() }
        } else if locks.problem != nil {
            Text("The keys of this vault cannot be read.")
                .font(.callout).foregroundStyle(palette.muted).multilineTextAlignment(.center)
            ActionButton(title: "Check Again") { locks.refresh() }
        } else {
            if model.canUseBiometrics {
                let kind = LocalBiometrics.kind
                Button {
                    Task { await model.unlockWithBiometrics() }
                } label: {
                    Label(kind.unlockTitle, icon: kind.symbol)
                }
                .buttonStyle(TouchButtonStyle(base: AppButtonStyle(.primary, palette: palette, isRoomy: true)))
                .disabled(model.busy)
                .padding(.vertical, 10)
            }
            if model.showsPassword {
                passwordSection
            } else {
                // A link, by the wish of the owner (docs/09): the biometry stays the one button of the screen.
                Button(UnlockPanelModel.passwordLinkTitle) { model.showPassword() }
                    .buttonStyle(.borderless)
                    .frame(minHeight: 44)
                    .disabled(model.busy)
            }
        }
    }

    @ViewBuilder private var passwordSection: some View {
        @Bindable var model = model
        SecureField("Password", text: $model.password)
            .formField()
            .submitLabel(.go)
            .focused($passwordFocused)
            .onAppear { passwordFocused = model.typesPassword }
            .onSubmit { Task { await model.unlockWithPassword() } }
            .disabled(model.busy)
        ActionButton(title: "Unlock") { Task { await model.unlockWithPassword() } }
            .disabled(!model.canUnlockWithPassword)
        recoverySection
    }

    @ViewBuilder private var recoverySection: some View {
        @Bindable var model = model
        DisclosureGroup("Forgot the password?", isExpanded: $model.showsRecovery) {
            if locks.hasRecoveryKey {
                VStack(alignment: .leading, spacing: 8) {
                    TextField("Recovery key (24 words)", text: $model.phrase, axis: .vertical)
                        .formField()
                        .lineLimit(3...5)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField("New password", text: $model.newPassword).formField()
                    ActionButton(title: "Reset Password and Unlock") { Task { await model.resetPassword() } }
                        .disabled(!model.canReset)
                }
                .padding(.top, 6)
            } else {
                Text("No recovery key was created for this vault. Without the password the notes cannot be opened.")
                    .font(.callout).foregroundStyle(palette.muted).padding(.top, 6)
            }
        }
        .padding(.top, 8)
    }
}

/// Why Face ID and Touch ID are not offered: the key could not be stored in the Keychain of the device. The password still unlocks.
struct DeviceKeyNotice: View {
    @Environment(\.themePalette) private var palette

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            AppIconView(.alert)
                .foregroundStyle(palette.muted)
                .accessibilityHidden(true)
            Text(
                """
                Face ID and Touch ID are not available because the key could not be stored on this device. \
                Unlock the notes with the password.
                """
            )
            .font(.callout)
            .foregroundStyle(palette.muted)
            .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Dialog

/// Confirmation (and the first set-up of the password) for locking and unlocking for good, the unlocking of all notes
/// and the recovery key.
struct LockFlowSheet: View {
    let session: VaultSession
    let onClose: () -> Void
    @State private var model: LockFlowModel
    @Environment(\.themePalette) private var palette

    init(session: VaultSession, flow: LockFlow, onClose: @escaping () -> Void) {
        self.session = session
        self.onClose = onClose
        _model = State(initialValue: LockFlowModel(session: session, flow: flow))
    }

    private var locks: VaultLockModel { session.locks }

    var body: some View {
        NavigationStack {
            ScrollView {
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
                .padding(20)
            }
            .scrollBounceBehavior(.basedOnSize)
            .background(palette.background)
            .flatBar(title: model.isUnlockAll ? Text("Unlock Notes") : Text("Password Protection"))
            .toolbar {
                if model.recovery == nil, model.historyLoss == nil {
                    FlatToolbarItem(placement: .cancellationAction) {
                        Button(model.isDone ? "Done" : "Cancel", role: .cancel) { onClose() }
                    }
                }
            }
        }
        // The recovery key is shown once: a swipe does not dismiss it by mistake.
        .interactiveDismissDisabled(model.recovery != nil || model.historyLoss != nil)
        .task { await model.loadPlan() }
        .onDisappear { model.answerHistoryLoss(.cancel) }
    }

    @ViewBuilder private var unlockAll: some View {
        Text(model.title).font(.headline)
        Text(
            "Unlocks all protected notes of this vault until they lock again."
        )
        .fixedSize(horizontal: false, vertical: true)
        UnlockPanelView(session: session, startsWithRecovery: model.startsWithRecovery)
            .onChange(of: locks.state) { _, state in if state == .unlocked { onClose() } }
    }

    @ViewBuilder private var form: some View {
        @Bindable var model = model
        Text(model.title).font(.headline)
        Text(model.message).fixedSize(horizontal: false, vertical: true)
        LockFlowAttachments(model: model) { SharedAttachmentMenu(choice: $model.sharedChoice) }
        if model.needsSetUp {
            Text(model.setUpMessage)
                .font(.callout).foregroundStyle(palette.muted).fixedSize(horizontal: false, vertical: true)
            SecureField("Password", text: $model.password).formField()
            SecureField("Repeat the password", text: $model.repeated).formField()
            Toggle("Create a recovery key (24 words)", isOn: $model.withRecovery)
        }
        if let summary = model.summary {
            Text(summary).font(.callout).foregroundStyle(palette.muted).fixedSize(horizontal: false, vertical: true)
        }
        if let notice = model.orphanNotice {
            Text(notice).font(.callout).foregroundStyle(palette.muted).fixedSize(horizontal: false, vertical: true)
        }
        if !model.orphans.isEmpty {
            Button("Remove Attachment Protection") { Task { await model.releaseOrphans() } }
                .buttonStyle(TouchButtonStyle(base: AppButtonStyle(.primary, palette: palette)))
                .disabled(model.busy)
        }
        if let error = model.error {
            Text(error).font(.callout).foregroundStyle(.stateDanger).fixedSize(horizontal: false, vertical: true)
        }
        HistoryLossPrompt(model: model)
        if !model.isDone, model.historyLoss == nil {
            Button {
                Task { if await model.perform() { onClose() } }
            } label: {
                Text(verbatim: model.actionTitle)
            }
            .buttonStyle(TouchButtonStyle(base: AppButtonStyle(.primary, palette: palette)))
            .disabled(!model.canPerform)
        }
    }
}

/// What to do with attachments that other notes use too: a button of the app with a menu.
private struct SharedAttachmentMenu: View {
    @Binding var choice: SharedAttachmentChoice
    @Environment(\.themePalette) private var palette

    var body: some View {
        Menu {
            Picker("Shared attachments", selection: $choice) {
                ForEach(SharedAttachmentChoice.allCases, id: \.self) { Text(verbatim: $0.title) }
            }
        } label: {
            HStack(spacing: 6) {
                // The button has one line up to the accessibility sizes: a smaller text rather than a cut one.
                Text(verbatim: choice.title).minimumScaleFactor(0.6)
                AppIconView(.chevronsUpDown, size: 9)
            }
        }
        .menuStyle(.button)
        .buttonStyle(TouchButtonStyle(base: AppButtonStyle(.secondary, palette: palette)))
    }
}

/// The 24 words, shown once.
private struct RecoveryKeyView: View {
    let key: RecoveryKey
    let summary: String?
    let onDone: () -> Void
    @Environment(\.themePalette) private var palette

    var body: some View {
        Text("Your recovery key").font(.headline)
        Text("Write these 24 words down in this order and keep them safe. They are not shown again.")
            .fixedSize(horizontal: false, vertical: true)
        RecoveryKeyGrid(key: key)
        if let summary {
            Text(summary).font(.callout).foregroundStyle(palette.muted).fixedSize(horizontal: false, vertical: true)
        }
        HStack {
            ActionButton(title: "Copy") { RecoveryKeySheet.copy(key.phrase) }
            Spacer()
            ActionButton(title: "I Have Saved It", kind: .primary, action: onDone)
        }
    }
}
