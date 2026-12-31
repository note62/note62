import SharedUI
import SwiftUI
import SyncKit

/// Synchronization › Server (docs/09): the server, the credentials, the test and the switch of the open vault. The
/// logic is in `SyncSettingsModel` (SharedUI), the same as on the Mac; these views only show it.
struct SyncSettingsView: View {
    let service: SyncService
    @State private var model: SyncSettingsModel
    @State private var confirmsRemoval = false
    @State private var passwordMode: PasswordSheet.Mode?
    @State private var confirmsRenewal = false
    @State private var confirmsRecoveryRemoval = false
    /// Kept here, not made in the sheet: the form is drawn again whenever the service changes.
    @State private var conversion: SyncConversionModel?
    @Environment(\.themePalette) private var palette

    init(service: SyncService) {
        self.service = service
        _model = State(initialValue: SyncSettingsModel(service: service))
    }

    var body: some View {
        @Bindable var model = model
        Form {
            SyncServerSection(model: model, vaultName: service.vault.name)
            if model.kind == .webDAV { SyncHeadersSection(model: model) }
            Section {
                ActionButton(title: "Test Connection") { Task { await model.test() } }
                    .disabled(!model.canTest || model.testState == .testing)
                SyncTestResult(state: model.testState)
            }
            SyncEncryptionSection(
                model: model, service: service, passwordMode: $passwordMode, confirmsRenewal: $confirmsRenewal,
                confirmsRemoval: $confirmsRecoveryRemoval,
                convert: { conversion = SyncConversionSheet.makeModel(service: service, direction: $0) })
            enableSection
            if model.hasStoredSecret {
                Section {
                    ActionButton(title: "Remove Credentials…") { confirmsRemoval = true }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(palette.background)
        .encryptionDialogs(
            model: model, passwordMode: $passwordMode, confirmsRenewal: $confirmsRenewal,
            confirmsRemoval: $confirmsRecoveryRemoval
        )
        .sheet(isPresented: Binding(get: { conversion != nil }, set: { if !$0 { conversion = nil } })) {
            if let conversion {
                SyncConversionSheet(model: conversion) {
                    self.conversion = nil
                    Task { await model.load() }
                }
                .onDialogPalette()
            }
        }
        .navigationTitle("Server")
        .flatBar()
        .navigationBarTitleDisplayMode(.inline)
        .task { await model.load() }
        .confirmationDialog("Remove the credentials?", isPresented: $confirmsRemoval, titleVisibility: .visible) {
            Button("Remove Credentials", role: .destructive) {
                Task {
                    try? await service.removeCredentials()
                    await model.load()
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The synchronization of this vault stops. The notes on this device stay as they are.")
        }
    }

    private var enableSection: some View {
        let controls = SyncEnableControls(model: model)
        return Section {
            ActionButton(title: title(for: controls.action), kind: controls.action == .pause ? .secondary : .primary) {
                Task { await controls.perform(on: model) }
            }
            .disabled(!controls.isActionEnabled)
            if controls.showsApply {
                ActionButton(title: "Apply Changes", kind: .primary) { Task { await model.apply() } }
            }
            if let error = model.setupError { SetupErrorText(error: error) }
        } footer: {
            if controls.showsFirstRunNote {
                Text(
                    "Starting tests the connection first. The first run uploads the vault and downloads what is on the server."
                )
            }
        }
    }

    private func title(for action: SyncEnableControls.Action) -> LocalizedStringKey {
        switch action {
        case .start: "Start Synchronizing"
        case .pause: "Pause"
        case .resume: "Resume Synchronizing"
        }
    }
}

/// The address and the credentials of a server, in Synchronization › Server and in "Connect a Vault from a Server".
struct SyncServerSection: View {
    @Bindable var model: SyncSettingsModel
    /// Shown above the server, when the vault exists already.
    var vaultName: String?

    var body: some View {
        Section {
            if let vaultName { LabeledContent("Vault", value: vaultName) }
            Picker("Server Type", selection: $model.kind) {
                Text("WebDAV").tag(SyncAdapterKind.webDAV)
                Text(verbatim: "S3").tag(SyncAdapterKind.s3)
            }
            switch model.kind {
            case .webDAV: webDAVFields
            case .s3: s3Fields
            }
        } header: {
            Text("Server")
        } footer: {
            Text(
                // swiftlint:disable:next line_length
                "The user name and the password are kept in the Keychain of this device, never in a file or in a log. Locked notes are sent only as encrypted files."
            )
        }
    }

    @ViewBuilder private var webDAVFields: some View {
        TextField(
            "Address", text: $model.webDAVURL, prompt: Text(verbatim: "https://cloud.example.org/dav/Notes/")
        )
        .keyboardType(.URL)
        .plainInput()
        TextField("User", text: $model.user).plainInput()
        SecureField(
            "Password", text: $model.password,
            prompt: model.hasStoredSecret ? Text("Stored in the Keychain") : nil)
    }

    @ViewBuilder private var s3Fields: some View {
        TextField("Endpoint", text: $model.s3Endpoint, prompt: Text(verbatim: "https://s3.example.org"))
            .keyboardType(.URL)
            .plainInput()
        TextField("Region", text: $model.s3Region, prompt: Text(verbatim: "eu-central-1")).plainInput()
        TextField("Bucket", text: $model.s3Bucket).plainInput()
        TextField("Folder in the Bucket", text: $model.s3Prefix, prompt: Text(verbatim: "notes")).plainInput()
        Toggle("Path-style addressing", isOn: $model.s3PathStyle)
        TextField("Access Key ID", text: $model.accessKeyID).plainInput()
        SecureField(
            "Secret Access Key", text: $model.secretKey,
            prompt: model.hasStoredSecret ? Text("Stored in the Keychain") : nil)
    }
}

/// What came of the test of the connection.
struct SyncTestResult: View {
    let state: SyncSettingsModel.TestState

    var body: some View {
        switch state {
        case .idle:
            EmptyView()
        case .testing:
            ProgressView()
        case .passed(let protection):
            VStack(alignment: .leading, spacing: 2) {
                Label("The connection works.", icon: .checkCircle)
                    .foregroundStyle(.stateSuccess)
                Text(protectionText(protection)).font(.caption).foregroundStyle(.secondary)
            }
        case .failed(let failure):
            SyncFailureText(failure: failure)
        }
    }

    private func protectionText(_ protection: SyncProtection) -> LocalizedStringKey {
        switch protection {
        case .full: "Protection against concurrent writes: yes"
        case .partial: "Protection against concurrent writes: partial. Changes are checked before every overwrite."
        case .none: "Protection against concurrent writes: no. Changes are checked before every overwrite."
        }
    }
}

extension View {
    /// A field for an address, a name or a key: no capital letter, no autocorrection.
    func plainInput() -> some View {
        textInputAutocapitalization(.never).autocorrectionDisabled()
    }
}

/// The extra HTTP headers of a WebDAV account (for a reverse proxy that wants its own header). The names are kept
/// in the account, the values in the Keychain: a stored value is never shown again.
struct SyncHeadersSection: View {
    @Bindable var model: SyncSettingsModel

    var body: some View {
        Section {
            ForEach($model.headers) { $row in
                VStack(alignment: .leading) {
                    TextField("Header name", text: $row.name, prompt: Text(verbatim: "X-Proxy-Token"))
                        .plainInput()
                    SecureField(
                        "Header value", text: $row.value,
                        prompt: model.hasStoredHeaderValue(row.name) ? Text("Stored in the Keychain") : nil)
                    ActionButton(title: "Remove") { model.removeHeader(row.id) }
                }
            }
            ActionButton(title: "Add Header") { model.addHeader() }
                .disabled(model.headers.count >= CustomHeaders.maximumCount)
            if let problem = model.headerProblem {
                Label(HeaderProblemText.text(problem), icon: .alert)
                    .foregroundStyle(.stateWarning)
            }
        } header: {
            Text("Custom Headers")
        } footer: {
            Text(
                // swiftlint:disable:next line_length
                "For a reverse proxy that asks for its own header. The values are kept in the Keychain of this device, never in a file or in a log."
            )
        }
    }
}
