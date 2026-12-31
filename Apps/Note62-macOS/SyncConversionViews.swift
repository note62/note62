import LockKit
import SharedUI
import SwiftUI
import SyncKit
import ThemeKit

/// Settings › Synchronization › Encryption › "Encrypt the Existing Vault…" and "Turn Off Encryption…"
/// (`docs/06-sync.md`, ADR 0007, issue #631): the vault is converted to a new, empty place, and the account is switched
/// to it only after it was checked. The logic is in `SyncConversionModel` and `SyncService`; these views show it.
struct SyncConversionSheet: View {
    let model: SyncConversionModel
    let close: () -> Void
    @Environment(\.chrome) private var chrome

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            switch model.step {
            case .form: form
            case .recoveryKey(let key): recoveryKey(key)
            case .running: running
            case .done(let result): done(result)
            }
        }
        .padding(20)
        .frame(width: 480)
        .interactiveDismissDisabled(model.step != .form)
        .onDisappear {
            model.cancel()
            model.finish()
        }
    }

    // MARK: Form

    @ViewBuilder private var form: some View {
        Text(SyncConversionTexts.title(model.direction)).font(.headline)
        if let blocker = model.blocker {
            Label {
                SyncConversionBlockerText(blocker: blocker)
            } icon: {
                AppIconView(.alert).foregroundStyle(.stateWarning)
            }
            HStack {
                Spacer()
                Button("Close") { close() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(AppButtonStyle(.primary, palette: chrome))
            }
        } else {
            formBody
        }
    }

    @ViewBuilder private var formBody: some View {
        @Bindable var model = model
        Text(SyncConversionTexts.intro(model.direction)).fixedSize(horizontal: false, vertical: true)
        Form {
            Section(SyncConversionTexts.newPlaceHeader) {
                LabeledContent("Server Type") {
                    AppSegmentedControl(
                        options: [(SyncAdapterKind.webDAV, Text("WebDAV")), (SyncAdapterKind.s3, Text("S3"))],
                        selection: $model.kind)
                }
                switch model.kind {
                case .webDAV:
                    TextField("Address", text: $model.webDAVURL, prompt: Text(verbatim: ""))
                    TextField("User", text: $model.user, prompt: Text("Same as the old place (same server only)"))
                    SecureField("Password", text: $model.password, prompt: Text("Same as the old place"))
                case .s3:
                    TextField("Endpoint", text: $model.s3Endpoint, prompt: Text(verbatim: ""))
                    TextField("Region", text: $model.s3Region, prompt: Text(verbatim: ""))
                    TextField("Bucket", text: $model.s3Bucket)
                    TextField("Folder in the Bucket", text: $model.s3Prefix, prompt: Text(verbatim: ""))
                    TextField("Access Key ID", text: $model.accessKeyID, prompt: Text("Same as the old place"))
                    SecureField("Secret Access Key", text: $model.secretKey, prompt: Text("Same as the old place"))
                }
            }
            Section(SyncConversionTexts.passwordHeader(model.direction)) {
                SecureField("Password", text: $model.vaultPassword)
                if model.direction == .encrypt {
                    SecureField("Repeat the password", text: $model.vaultPasswordRepeat)
                }
                Toggle(SyncConversionTexts.acknowledgement(model.direction), isOn: $model.acknowledged)
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        Text(SyncConversionTexts.hint(model.direction))
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        Text(SyncConversionTexts.otherPlaceNote)
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        errors
        HStack {
            Button("Cancel", role: .cancel) {
                // Also while the preparation runs: a conversion that was closed must not go on.
                model.cancel()
                close()
            }
            .keyboardShortcut(.cancelAction)
            .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
            Spacer()
            Button(SyncConversionTexts.submit(model.direction)) { Task { await model.submit() } }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(AppButtonStyle(.primary, palette: chrome))
                .disabled(!model.canSubmit || !model.acknowledged)
        }
    }

    @ViewBuilder private var errors: some View {
        if let error = model.setupError { SetupErrorText(error: error) }
        if let problem = model.problem {
            SyncConversionProblemText(problem: problem)
            if model.leftovers > 0 {
                Label {
                    Text(SyncConversionTexts.leftovers(model.leftovers))
                } icon: {
                    AppIconView(.alert).foregroundStyle(.stateWarning)
                }
            }
        }
    }

    // MARK: Recovery key

    @ViewBuilder private func recoveryKey(_ key: RecoveryKey) -> some View {
        SyncConversionRecoveryKey(model: model, key: key)
    }

    // MARK: Running

    @ViewBuilder private var running: some View {
        Text(SyncConversionTexts.title(model.direction)).font(.headline)
        if let progress = model.service.conversion {
            if progress.phase == .uploading, progress.total > 0 {
                ProgressView(value: Double(progress.handled), total: Double(progress.total))
                Text(SyncConversionTexts.uploading(progress.handled, of: progress.total))
            } else {
                ProgressView().controlSize(.small)
                Text(SyncConversionTexts.phase(progress.phase))
            }
        } else {
            ProgressView().controlSize(.small)
        }
        Text(SyncConversionTexts.runningNote)
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        HStack {
            Spacer()
            Button("Cancel Conversion") { model.cancel() }
                .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
                .disabled(model.service.conversion?.phase == .switching)
        }
    }

    // MARK: Done

    @ViewBuilder private func done(_ result: ConversionResult) -> some View {
        Label(SyncConversionTexts.doneTitle(result.direction), icon: .checkCircle)
            .font(.headline)
            .foregroundStyle(.stateSuccess)
        Text(SyncConversionTexts.uploaded(result.fileCount))
            .fixedSize(horizontal: false, vertical: true)
        VStack(alignment: .leading, spacing: 8) {
            Label {
                Text(SyncConversionTexts.oldPlaceNote(result.direction))
            } icon: {
                AppIconView(.alert).foregroundStyle(.stateWarning)
            }
            Label {
                Text(SyncConversionTexts.otherDevicesNote(result.direction))
            } icon: {
                AppIconView(.alert).foregroundStyle(.stateWarning)
            }
            if !result.notTransferred.isEmpty {
                Label {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(SyncConversionTexts.leftOut(result.notTransferred.count))
                        ForEach(result.notTransferred.prefix(5), id: \.path) { file in
                            Text(verbatim: file.path).font(.caption.monospaced()).foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                    }
                } icon: {
                    AppIconView(.alert).foregroundStyle(.stateWarning)
                }
            }
            if result.direction == .decrypt {
                if result.keyRemovalFailed {
                    Label {
                        Text(SyncConversionTexts.keyRemovalFailed)
                    } icon: {
                        AppIconView(.alert).foregroundStyle(.stateWarning)
                    }
                } else {
                    Text(SyncConversionTexts.keyRemoved).foregroundStyle(.secondary)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        HStack {
            Spacer()
            Button("Done") { close() }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(AppButtonStyle(.primary, palette: chrome))
        }
    }
}

/// The recovery key of the new vault, shown before anything is written to the new place.
private struct SyncConversionRecoveryKey: View {
    let model: SyncConversionModel
    let key: RecoveryKey
    @State private var saved = false
    @Environment(\.chrome) private var chrome

    var body: some View {
        Text("Your recovery key").font(.headline)
        Text(SyncConversionTexts.recoveryKeyIntro)
            .fixedSize(horizontal: false, vertical: true)
        RecoveryKeyWordsView(key: key)
        Text(SyncConversionTexts.recoveryKeyWarning)
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        Toggle(SyncConversionTexts.recoveryKeySaved, isOn: $saved)
        if let error = model.setupError { SetupErrorText(error: error) }
        HStack {
            Button("Back") { model.cancel() }
                .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
            Spacer()
            Button("Encrypt and Upload") { Task { await model.confirmRecoveryKeySaved() } }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(AppButtonStyle(.primary, palette: chrome))
                .disabled(!saved || model.isWorking)
        }
    }
}

/// Why the synchronization is not ready for a conversion.
struct SyncConversionBlockerText: View {
    let blocker: SyncConversionBlocker

    var body: some View {
        Text(SyncConversionTexts.blocker(blocker))
    }
}

/// What went wrong with the conversion, in words: always with what it means for the data (nothing was changed).
struct SyncConversionProblemText: View {
    let problem: SyncConversionProblem

    var body: some View {
        switch problem {
        case .connection(let failure):
            SyncFailureText(failure: failure)
        case .namesTooLong(let paths):
            VStack(alignment: .leading, spacing: 3) {
                label(SyncConversionTexts.namesTooLong)
                pathList(paths)
            }
        case .transferFailed(let paths):
            VStack(alignment: .leading, spacing: 3) {
                label(SyncConversionTexts.transferFailed)
                pathList(paths)
            }
        default:
            label(SyncConversionTexts.problem(problem))
        }
    }

    private func label(_ text: LocalizedStringKey) -> some View {
        Label {
            Text(text)
        } icon: {
            AppIconView(.alert).foregroundStyle(.stateWarning)
        }
    }

    @ViewBuilder private func pathList(_ paths: [String]) -> some View {
        ForEach(paths.prefix(5), id: \.self) { path in
            Text(verbatim: path).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
        }
        if paths.count > 5 {
            Text(SyncConversionTexts.more(paths.count - 5)).font(.caption).foregroundStyle(.secondary)
        }
    }
}
