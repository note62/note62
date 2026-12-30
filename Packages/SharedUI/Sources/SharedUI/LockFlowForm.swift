#if os(macOS)
import AppKit
import IconKitUI
import LockKit
import SwiftUI
import ThemeKit
import VaultKit

/// The dialog of the Mac for protecting and unprotecting a note or a folder (docs/16): the confirmation, the first
/// set-up of the password and the recovery key. The work is in ``LockFlowModel``.
public struct LockFlowForm<SharedChoice: View>: View {
    @Bindable private var model: LockFlowModel
    private let palette: ThemePalette
    private let onClose: () -> Void
    private let sharedChoice: SharedChoice

    /// `sharedChoice`: the control for `model.sharedChoice`, shown when other notes use the attachments too.
    public init(
        model: LockFlowModel, palette: ThemePalette, onClose: @escaping () -> Void,
        @ViewBuilder sharedChoice: () -> SharedChoice
    ) {
        self.model = model
        self.palette = palette
        self.onClose = onClose
        self.sharedChoice = sharedChoice()
    }

    public var body: some View {
        if let recovery = model.recovery, model.historyLoss == nil {
            RecoveryKeyForm(key: recovery, model: model, palette: palette, onDone: onClose)
        } else {
            // The plan is read after the sheet opened and may add texts: they scroll in a sheet that does not grow.
            SheetLayout(title: Text(model.title), rigidHeight: 0) {
                texts
            } controls: {
                if model.needsSetUp { passwordFields }
                LockFlowOutcome(model: model, palette: palette)
                if model.historyLoss == nil { buttons } else { HistoryLossPrompt(model: model, palette: palette) }
            }
        }
    }

    @ViewBuilder private var texts: some View {
        Text(model.message).fixedSize(horizontal: false, vertical: true)
        if case .lock = model.flow { attachments }
    }

    /// The warning belongs to the fields: it does not scroll away with the texts.
    @ViewBuilder private var passwordFields: some View {
        Text(model.setUpMessage).font(.callout).fixedSize(horizontal: false, vertical: true)
        SecureField("Password", text: $model.password).textFieldStyle(.roundedBorder)
        SecureField("Repeat the password", text: $model.repeated).textFieldStyle(.roundedBorder)
        Toggle("Create a recovery key (24 words)", isOn: $model.withRecovery)
    }

    private var buttons: some View {
        HStack {
            Spacer()
            Button(model.isDone ? "Done" : "Cancel", role: .cancel) { onClose() }
                .keyboardShortcut(.cancelAction)
                .buttonStyle(AppButtonStyle(.secondary, palette: palette))
            if !model.orphans.isEmpty {
                Button("Remove Attachment Protection") { Task { await model.releaseOrphans() } }
                    .buttonStyle(AppButtonStyle(.primary, palette: palette))
                    .disabled(model.busy)
            }
            if !model.isDone {
                Button(model.actionTitle) {
                    Task { if await model.perform() { onClose() } }
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(AppButtonStyle(.primary, palette: palette))
                .disabled(!model.canPerform)
            }
        }
    }

    /// The first names of a list, for a sentence.
    private static func names(_ paths: [String]) -> String {
        paths.prefix(3).map { VaultPath.name(of: $0) }.joined(separator: ", ")
    }

    /// What happens to the attachments: encrypted with the note, shared ones asked about, too big ones named.
    @ViewBuilder private var attachments: some View {
        // Holds the line of the counts until they are known, so that the sheet opens in its final height.
        if model.isPlanning, model.isFolder {
            Text(verbatim: " ").font(.callout).accessibilityHidden(true)
        }
        // A folder says how much is encrypted and which files are not; a note says it about its attachments.
        ForEach(model.folderNotices, id: \.self) { notice in
            Text(notice).font(.callout).fixedSize(horizontal: false, vertical: true)
        }
        if model.folderScope == nil, !model.plan.exclusive.isEmpty {
            Text(
                "\(model.plan.exclusive.count) attachments used only by this note will be encrypted too."
            )
            .font(.callout).fixedSize(horizontal: false, vertical: true)
        }
        if !model.plan.shared.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text(
                    "Attachments used by other notes too (\(model.plan.shared.count)): \(Self.names(model.plan.shared.map(\.path)))"
                )
                .font(.callout).fixedSize(horizontal: false, vertical: true)
                sharedChoice.accessibilityLabel("Shared attachments")
            }
        }
        if model.folderScope == nil, !model.plan.tooLarge.isEmpty {
            Text("These attachments are over 50 MB and stay readable: \(Self.names(model.plan.tooLarge))")
                .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// What the action ended with: what went wrong in a folder, the offer for the attachments left over, an error, and
/// that Touch ID is not available.
private struct LockFlowOutcome: View {
    let model: LockFlowModel
    let palette: ThemePalette

    var body: some View {
        if let summary = model.summary {
            Text(summary).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        if let notice = model.orphanNotice {
            Text(notice).font(.callout).fixedSize(horizontal: false, vertical: true)
        }
        if let error = model.error {
            Text(error).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
        }
        if model.session.locks.deviceKeyStoreFailed { DeviceKeyNotice(palette: palette) }
    }
}

/// The question when a saved conversation of the agent cannot be encrypted: delete it and protect the notes, or leave
/// everything as it is (docs/16). Shown instead of the buttons of the lock dialog.
private struct HistoryLossPrompt: View {
    let model: LockFlowModel
    let palette: ThemePalette

    var body: some View {
        Text(model.historyLossMessage)
            .font(.callout)
            .fixedSize(horizontal: false, vertical: true)
        HStack {
            Spacer()
            Button("Do Not Protect", role: .cancel) { model.answerHistoryLoss(.cancel) }
                .keyboardShortcut(.cancelAction)
                .buttonStyle(AppButtonStyle(.secondary, palette: palette))
            Button("Delete Conversations and Protect", role: .destructive) {
                model.answerHistoryLoss(.deleteAndProtect)
            }
            .buttonStyle(AppButtonStyle(.primary, palette: palette))
        }
    }
}

/// Why Touch ID is not offered: the key could not be stored in the Keychain (for example a build without the
/// Keychain entitlement). The password still unlocks.
public struct DeviceKeyNotice: View {
    private let palette: ThemePalette

    public init(palette: ThemePalette) {
        self.palette = palette
    }

    public var body: some View {
        HStack(alignment: .top, spacing: 8) {
            AppIconView(.alert)
                .foregroundStyle(palette.muted)
                .accessibilityHidden(true)
            Text(
                """
                Touch ID is not available because its key could not be stored on this Mac. \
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

/// The 24 words, shown once.
private struct RecoveryKeyForm: View {
    let key: RecoveryKey
    let model: LockFlowModel
    let palette: ThemePalette
    let onDone: () -> Void

    var body: some View {
        SheetLayout(title: Text("Your recovery key")) {
            Text("Write these 24 words down in this order and keep them safe. They are not shown again.")
                .fixedSize(horizontal: false, vertical: true)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .leading), count: 3), spacing: 6) {
                ForEach(Array(key.words.enumerated()), id: \.offset) { index, word in
                    Text("\(index + 1). \(word)").font(.body.monospaced()).textSelection(.enabled)
                }
            }
            .padding(10)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
        } controls: {
            if let summary = model.summary {
                Text(summary).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if model.session.locks.deviceKeyStoreFailed { DeviceKeyNotice(palette: palette) }
            HStack {
                Button("Copy") { copy() }
                    .buttonStyle(AppButtonStyle(.secondary, palette: palette))
                Spacer()
                Button("I Have Saved It", action: onDone)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(AppButtonStyle(.primary, palette: palette))
            }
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
#endif
