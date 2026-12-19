import AgentKit
import SharedUI
import SwiftUI

/// The settings of the agent on iOS: the API key of each provider (docs/09). The key goes to the Keychain and is
/// never shown again; the form only says whether one is stored.
struct AgentSettingsSheet: View {
    let settings: AgentSettingsModel
    @Environment(\.dismiss) private var dismiss

    private let providers: [ProviderKind] = ProviderKind.allCases.filter {
        $0.requiresAPIKey && AgentPlatformPolicy.iOS.offers(ProviderChoice($0))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach(providers, id: \.self) { kind in
                        AgentKeyRow(settings: settings, kind: kind)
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
                RemoteAgentsSection(settings: settings)
            }
            .navigationTitle("Agent Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .task { await settings.refreshAllKeys() }
        }
    }
}

private struct AgentKeyRow: View {
    let settings: AgentSettingsModel
    let kind: ProviderKind
    @State private var key = ""
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            LabeledContent(kind.displayName) {
                switch settings.keyState(for: kind) {
                case .stored: Label("Stored", icon: .checkCircle).foregroundStyle(.secondary)
                case .unavailable: Text("Keychain unavailable").foregroundStyle(.red)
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
            if failed { Text("The key could not be stored.").font(.footnote).foregroundStyle(.red) }
        }
    }

    private func save() {
        let value = key
        key = ""
        Task { failed = !(await settings.saveKey(value, for: kind)) }
    }
}
