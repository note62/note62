import AgentKit
import SharedUI
import SwiftUI

/// The settings of the agent on iOS (docs/09): the API key and the model of each provider, the remote agents and the
/// settings of the open vault (`AgentVaultSettings.swift`). A key goes to the Keychain and is never shown again. All but
/// the keys are kept per vault, as on the Mac.
struct AgentSettingsSheet: View {
    let settings: AgentSettingsModel
    let session: VaultSession
    /// Closes the sheets of the agent and shows the note (the rules of the vault).
    let openNote: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var showsWizard = false

    private var vaultID: UUID { session.vault.id }

    private let providers: [ProviderKind] = ProviderKind.allCases.filter {
        $0.requiresAPIKey && AgentPlatformPolicy.iOS.offers(ProviderChoice($0))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach(providers, id: \.self) { kind in
                        AgentKeyRow(settings: settings, kind: kind, vaultID: vaultID)
                    }
                } header: {
                    Text("API Keys")
                } footer: {
                    Text(
                        """
                        The agent talks to the provider through its API. Keys are kept in the Keychain of this device \
                        and never in a file or in the vault.
                        """
                    )
                }
                RemoteAgentsSection(settings: settings, vaultID: vaultID)
                AgentVaultRulesSection(session: session, openNote: openNote, showsWizard: $showsWizard)
                AgentPrivacySection(settings: settings, session: session)
                AgentConversationsSection(settings: settings, vaultID: vaultID)
            }
            .flatForm()
            .navigationDestination(isPresented: $showsWizard) {
                AgentWizardForm(session: session, openNote: openNote)
                    .flatBar()
                    .flatBack()
            }
            .navigationTitle("Agent Settings")
            .flatBar()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                FlatToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .task { await settings.refreshAllKeys() }
            // A vault that has no settings of its own yet gets them, as on the Mac.
            .task { settings.ensureOwnSettings(for: vaultID) }
        }
        .environment(\.buttonsOnCard, true)
    }
}

private struct AgentKeyRow: View {
    let settings: AgentSettingsModel
    let kind: ProviderKind
    let vaultID: UUID
    @State private var key = ""
    @State private var model = ""
    @State private var loaded = false
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            LabeledContent(kind.displayName) {
                switch settings.keyState(for: kind) {
                case .stored: Label("Stored", icon: .checkCircle).foregroundStyle(.secondary)
                case .unavailable: Text("Keychain unavailable").foregroundStyle(.stateDanger)
                case .unknown, .missing: Text("No key").foregroundStyle(.secondary)
                }
            }
            HStack {
                SecureField("API key", text: $key)
                    .textContentType(.password)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .onSubmit(save)
                Button("Save", action: save).disabled(key.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if settings.keyState(for: kind) == .stored {
                Button("Remove Key", role: .destructive) { Task { await settings.removeKey(for: kind) } }
            }
            if failed { Text("The key could not be stored.").font(.footnote).foregroundStyle(.stateDanger) }
            LabeledContent("Model") {
                TextField("Model", text: $model, prompt: Text(verbatim: kind.defaultModel))
                    .multilineTextAlignment(.trailing)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .onChange(of: model) { saveModel() }
            }
        }
        .onAppear {
            guard !loaded else { return }
            model = settings.model(for: kind, vault: vaultID)
            loaded = true
        }
    }

    /// Written as it is typed, so a choice is not lost when the sheet is swiped away.
    private func saveModel() {
        let typed = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard loaded, typed != settings.model(for: kind, vault: vaultID) else { return }
        settings.setModel(typed, for: kind, vault: vaultID)
    }

    private func save() {
        let value = key
        key = ""
        Task { failed = !(await settings.saveKey(value, for: kind)) }
    }
}
