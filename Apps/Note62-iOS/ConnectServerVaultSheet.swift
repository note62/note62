import SharedUI
import SwiftUI
import SyncKit
import ThemeKit

/// "Connect a Vault from a Server" (#1214, docs/09): the name, the server and the password of an encrypted vault. The
/// logic is in `ConnectServerVaultModel`; the fields of the server are the ones of Synchronization › Server.
struct ConnectServerVaultSheet: View {
    let appModel: AppModel
    /// "Create New Vault…" of an empty server: asked for, and opened once this sheet is gone.
    let createVault: () -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.themePalette) private var palette
    @State private var model: ConnectServerVaultModel?
    /// The step that runs; closing the dialog cancels it.
    @State private var work: Task<Void, Never>?

    init(appModel: AppModel, createVault: @escaping () -> Void) {
        self.appModel = appModel
        self.createVault = createVault
        _model = State(initialValue: appModel.makeConnectServerVaultModel())
    }

    var body: some View {
        NavigationStack {
            Form {
                if let model { content(model) }
            }
            .scrollContentBackground(.hidden)
            .background(palette.background)
            .navigationTitle("Connect a Vault")
            .flatBar()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                FlatToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) {
                        // At once: `onDisappear` comes after the dismissal animation, a setup that finishes during it
                        // would still open the vault.
                        cancel()
                        dismiss()
                    }
                    .keyboardShortcut(.cancelAction)
                }
                FlatToolbarItem(placement: .confirmationAction) { confirmation }
            }
        }
        .environment(\.buttonsOnCard, true)
        // A swipe would cancel a test or a download that is being set up without saying so.
        .interactiveDismissDisabled(model?.isWorking == true)
        .task { await model?.prepare() }
        .onDisappear(perform: cancel)
        .onChange(of: model?.step) { _, step in
            guard case .done(let folder) = step else { return }
            let appModel = appModel
            // Not the task of the dialog: the opening outlives it.
            Task { await appModel.open(folder: folder) }
            dismiss()
        }
    }

    @ViewBuilder private var confirmation: some View {
        if let model {
            switch model.step {
            case .form:
                Button("Connect") { run { await model.connect() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!model.canConnect)
            case .password:
                Button("Unlock") { run { await model.unlock() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(
                        model.isWorking
                            || (model.usesRecoveryKey ? model.recoveryPhrase : model.password).isEmpty)
            case .confirmDownload:
                Button("Download") { run { await model.confirmDownload() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.isWorking)
            case .emptyServer, .done:
                EmptyView()
            }
        }
    }

    @ViewBuilder private func content(_ model: ConnectServerVaultModel) -> some View {
        switch model.step {
        case .form: form(model)
        case .password: password(model)
        case .confirmDownload(let totals): confirm(totals)
        case .emptyServer: emptyServer
        case .done: EmptyView()
        }
        if model.isWorking {
            Section { ProgressView("Connecting to the server…") }
        }
        if model.connectionFailure != nil || model.setupError != nil {
            Section {
                if let failure = model.connectionFailure { SyncFailureText(failure: failure) }
                if let error = model.setupError { SetupErrorText(error: error) }
            }
        }
    }

    @ViewBuilder private func form(_ model: ConnectServerVaultModel) -> some View {
        @Bindable var model = model
        Section {
            TextField(String(), text: $model.name)
                .accessibilityLabel(Text("Vault Name"))
        } header: {
            Text("Vault Name")
        } footer: {
            if let hint = model.nameHint {
                Label(hint, icon: .alert).foregroundStyle(palette.danger)
            }
        }
        .disabled(model.isWorking)
        if let settings = model.settings {
            SyncServerSection(model: settings)
                .disabled(model.isWorking)
            if settings.kind == .webDAV { SyncHeadersSection(model: settings).disabled(model.isWorking) }
            if settings.testState != .idle || settings.setupError != nil {
                Section {
                    SyncTestResult(state: settings.testState)
                    if let error = settings.setupError { SetupErrorText(error: error) }
                }
            }
        }
    }

    @ViewBuilder private func password(_ model: ConnectServerVaultModel) -> some View {
        @Bindable var model = model
        Section {
            if model.usesRecoveryKey {
                TextField("Recovery key (24 words)", text: $model.recoveryPhrase, axis: .vertical)
                    .plainInput()
            } else {
                SecureField("Password", text: $model.password)
                    // iCloud Keychain may deliver the shared key later (ADR 0007).
                    .task(id: scenePhase) { if scenePhase == .active { await model.lookForSharedKey() } }
            }
            Toggle("Use the recovery key", isOn: $model.usesRecoveryKey)
        } header: {
            Text("Encryption")
        } footer: {
            Text("The vault on the server is encrypted. Enter its password to read it; nothing on the server changes.")
        }
        .disabled(model.isWorking)
    }

    private func confirm(_ totals: RemoteTotals) -> some View {
        Section {
            LabeledContent("Files on the Server") { Text(totals.files, format: .number) }
            LabeledContent("Size") { Text(totals.bytes, format: .byteCount(style: .file)) }
        } footer: {
            Text("This connection is expensive or limited, for example mobile data. Download the vault now?")
        }
    }

    private var emptyServer: some View {
        Section {
            Text("There are no notes on this server.")
            ActionButton(title: "Create New Vault…", kind: .primary) {
                createVault()
                dismiss()
            }
        }
    }

    private func run(_ step: @escaping () async -> Void) {
        let previous = work
        work = Task {
            await previous?.value
            await step()
        }
    }

    /// The setup is removed after the step that runs has ended; a vault that is downloading stays.
    private func cancel() {
        guard let model else { return }
        let running = work
        running?.cancel()
        Task {
            await running?.value
            await model.discard()
        }
    }
}

/// What a vault that was connected from a server says until everything is here (#1214).
struct FirstDownloadStrip: View {
    let service: SyncService?
    @Environment(\.themePalette) private var palette

    var body: some View {
        if let service, service.isInitialDownloadPending {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    text(service)
                    Spacer(minLength: 8)
                    button(service)
                }
                VStack(alignment: .leading, spacing: 6) {
                    text(service)
                    button(service)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(.callout)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(palette.background)
        }
    }

    private func text(_ service: SyncService) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("The vault is not downloaded completely")
                .fontWeight(.medium)
                .foregroundStyle(palette.text)
            if let progress = service.initialDownloadProgress, service.isRunning {
                Text("Downloading: \(progress.handled) of \(progress.total) files")
                    .foregroundStyle(palette.muted)
            }
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func button(_ service: SyncService) -> some View {
        if service.isRunning {
            ProgressView()
        } else {
            ActionButton(title: service.isEnabled ? "Sync Now" : "Resume Synchronizing") {
                Task {
                    if !service.isEnabled { try? await service.setEnabled(true) }
                    await service.syncNow()
                }
            }
        }
    }
}
