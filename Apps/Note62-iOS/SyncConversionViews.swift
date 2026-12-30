import LockKit
import SharedUI
import SwiftUI
import SyncKit
import UIKit

/// Synchronization › Server › Encryption › "Encrypt the Existing Vault…" and "Turn Off Encryption…"
/// (`docs/06-sync.md`, ADR 0007, issue #1160): the flow and the texts of the Mac over `SyncConversionModel`. iOS
/// suspends an app in the background, so the model is given ``ConversionKeepAlive``.
struct SyncConversionSheet: View {
    let model: SyncConversionModel
    let close: () -> Void
    @Environment(\.themePalette) private var palette
    @Environment(\.scenePhase) private var scenePhase

    static func makeModel(service: SyncService, direction: EncryptionConversion) -> SyncConversionModel {
        let model = SyncConversionModel(service: service, direction: direction)
        model.keepAlive = ConversionKeepAlive(
            time: SystemBackgroundTime(), keepAwake: { UIApplication.shared.isIdleTimerDisabled = $0 })
        return model
    }

    var body: some View {
        NavigationStack {
            Form {
                switch model.step {
                case .form: form
                case .recoveryKey(let key): SyncConversionRecoveryKey(model: model, key: key)
                case .running: running
                case .done(let result): SyncConversionDone(result: result)
                }
            }
            .scrollContentBackground(.hidden)
            .background(palette.background)
            .navigationTitle(SyncConversionTexts.title(model.direction))
            .flatBar()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbar }
        }
        .interactiveDismissDisabled(model.step != .form)
        .onDisappear {
            model.cancel()
            model.finish()
        }
        .onChange(of: scenePhase) {
            if scenePhase == .background {
                model.appDidEnterBackground()
            } else {
                model.appDidLeaveBackground()
            }
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        switch model.step {
        case .form:
            FlatToolbarItem(placement: .cancellationAction) {
                Button(model.blocker == nil ? "Cancel" : "Close", role: .cancel) {
                    // Also while the preparation runs: a conversion that was closed must not go on.
                    model.cancel()
                    close()
                }
            }
            if model.blocker == nil {
                FlatToolbarItem(placement: .confirmationAction) {
                    Button(SyncConversionTexts.submit(model.direction)) { Task { await model.submit() } }
                        .disabled(!model.canSubmit || !model.acknowledged)
                }
            }
        case .recoveryKey:
            FlatToolbarItem(placement: .cancellationAction) { Button("Back") { model.cancel() } }
        case .running:
            FlatToolbarItem(placement: .cancellationAction) {
                Button("Cancel Conversion", role: .cancel) { model.cancel() }
                    .disabled(model.service.conversion?.phase == .switching)
            }
        case .done:
            FlatToolbarItem(placement: .confirmationAction) { Button("Done") { close() } }
        }
    }

    // MARK: Form

    @ViewBuilder private var form: some View {
        if let blocker = model.blocker {
            Section {
                WarningLabel(text: SyncConversionTexts.blocker(blocker))
            }
        } else {
            formBody
        }
    }

    @ViewBuilder private var formBody: some View {
        @Bindable var model = model
        SyncConversionProblemSection(model: model)
        Section {
            Text(SyncConversionTexts.intro(model.direction))
            if model.isWorking { ProgressView() }
        }
        Section {
            Picker("Server Type", selection: $model.kind) {
                Text("WebDAV").tag(SyncAdapterKind.webDAV)
                Text(verbatim: "S3").tag(SyncAdapterKind.s3)
            }
            switch model.kind {
            case .webDAV:
                TextField("Address", text: $model.webDAVURL, prompt: Text(verbatim: ""))
                    .keyboardType(.URL)
                    .plainInput()
                TextField("User", text: $model.user, prompt: Text("Same as the old place (same server only)"))
                    .plainInput()
                SecureField("Password", text: $model.password, prompt: Text("Same as the old place"))
            case .s3:
                TextField("Endpoint", text: $model.s3Endpoint, prompt: Text(verbatim: ""))
                    .keyboardType(.URL)
                    .plainInput()
                TextField("Region", text: $model.s3Region, prompt: Text(verbatim: "")).plainInput()
                TextField("Bucket", text: $model.s3Bucket).plainInput()
                TextField("Folder in the Bucket", text: $model.s3Prefix, prompt: Text(verbatim: "")).plainInput()
                TextField("Access Key ID", text: $model.accessKeyID, prompt: Text("Same as the old place"))
                    .plainInput()
                SecureField("Secret Access Key", text: $model.secretKey, prompt: Text("Same as the old place"))
            }
        } header: {
            Text(SyncConversionTexts.newPlaceHeader)
        } footer: {
            Text(SyncConversionTexts.otherPlaceNote)
        }
        Section {
            SecureField("Password", text: $model.vaultPassword)
            if model.direction == .encrypt {
                SecureField("Repeat the password", text: $model.vaultPasswordRepeat)
            }
            Toggle(SyncConversionTexts.acknowledgement(model.direction), isOn: $model.acknowledged)
        } header: {
            Text(SyncConversionTexts.passwordHeader(model.direction))
        } footer: {
            Text(SyncConversionTexts.hint(model.direction))
        }
    }

    // MARK: Running

    @ViewBuilder private var running: some View {
        Section {
            if let progress = model.service.conversion {
                if progress.phase == .uploading, progress.total > 0 {
                    ProgressView(value: Double(progress.handled), total: Double(progress.total))
                    Text(SyncConversionTexts.uploading(progress.handled, of: progress.total))
                } else {
                    ProgressView()
                    Text(SyncConversionTexts.phase(progress.phase))
                }
            } else {
                ProgressView()
            }
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                Text(SyncConversionTexts.runningNote)
                Text("Keep Note62 open. If you leave it for longer, the conversion stops.")
            }
        }
    }
}

/// A warning with its icon, as a row of the form.
private struct WarningLabel: View {
    let text: LocalizedStringKey

    var body: some View {
        Label {
            Text(text)
        } icon: {
            AppIconView(.alert).foregroundStyle(.orange)
        }
    }
}

/// What the last attempt failed with, and what it means for the data.
private struct SyncConversionProblemSection: View {
    let model: SyncConversionModel

    var body: some View {
        if model.setupError != nil || model.problem != nil {
            Section {
                if let error = model.setupError { SetupErrorText(error: error) }
                if model.wasInterrupted {
                    WarningLabel(
                        text:
                            // swiftlint:disable:next line_length
                            "The conversion was stopped because Note62 was left in the background too long. This device still uses the old place, which was not changed."
                    )
                    if model.leftovers == 0 { Text("Nothing of this conversion is left on the new place.") }
                } else if let problem = model.problem {
                    text(of: problem)
                }
                if model.leftovers > 0 { WarningLabel(text: SyncConversionTexts.leftovers(model.leftovers)) }
            }
        }
    }

    @ViewBuilder private func text(of problem: SyncConversionProblem) -> some View {
        switch problem {
        case .connection(let failure):
            SyncFailureText(failure: failure)
            stayed
        case .namesTooLong(let paths):
            WarningLabel(text: SyncConversionTexts.namesTooLong)
            pathList(paths)
            stayed
        case .transferFailed(let paths):
            WarningLabel(text: SyncConversionTexts.transferFailed)
            pathList(paths)
        default:
            WarningLabel(text: SyncConversionTexts.problem(problem))
        }
    }

    /// For the errors whose words do not say it.
    private var stayed: some View {
        Text("This device still uses the old place, which was not changed.")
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

/// The recovery key of the new vault, shown before anything is written to the new place.
private struct SyncConversionRecoveryKey: View {
    let model: SyncConversionModel
    let key: RecoveryKey
    @State private var saved = false

    var body: some View {
        Section {
            Text("Your recovery key").font(.headline)
            Text(SyncConversionTexts.recoveryKeyIntro)
            RecoveryKeyWords(key: key)
        } footer: {
            Text(SyncConversionTexts.recoveryKeyWarning)
        }
        Section {
            Toggle(SyncConversionTexts.recoveryKeySaved, isOn: $saved)
            if let error = model.setupError { SetupErrorText(error: error) }
            ActionButton(title: "Encrypt and Upload", kind: .primary) {
                Task { await model.confirmRecoveryKeySaved() }
            }
            .disabled(!saved || model.isWorking)
        }
    }
}

/// The result with what to do on the other devices and with the old place.
private struct SyncConversionDone: View {
    let result: ConversionResult

    var body: some View {
        Section {
            Label(SyncConversionTexts.doneTitle(result.direction), icon: .checkCircle)
                .font(.headline)
                .foregroundStyle(.green)
            Text(SyncConversionTexts.uploaded(result.fileCount))
        }
        Section {
            WarningLabel(text: SyncConversionTexts.oldPlaceNote(result.direction))
            WarningLabel(text: SyncConversionTexts.otherDevicesNote(result.direction))
            if !result.notTransferred.isEmpty {
                WarningLabel(text: SyncConversionTexts.leftOut(result.notTransferred.count))
                ForEach(result.notTransferred.prefix(5), id: \.path) { file in
                    Text(verbatim: file.path).font(.caption.monospaced()).foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            }
            if result.direction == .decrypt {
                if result.keyRemovalFailed {
                    WarningLabel(text: SyncConversionTexts.keyRemovalFailed)
                } else {
                    Text(SyncConversionTexts.keyRemoved).foregroundStyle(.secondary)
                }
            }
        }
    }
}
