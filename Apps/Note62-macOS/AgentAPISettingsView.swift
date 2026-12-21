import AgentKit
import SharedUI
import SwiftUI
import ThemeKit

/// "Agents via API" (docs/09, "Nastavení > Agent"): one row for Anthropic, OpenAI, Google Gemini and Ollama in the
/// layout of "Agents on this Mac" (`APIAgentRows`), with the key, the model and the address of Ollama under it.
struct APIAgentsSection: View {
    let vaultID: UUID?
    @Environment(AgentSettingsModel.self) private var settings
    /// Whether Ollama answers on its address; asked again when the address changes.
    @State private var ollama = OllamaReachability.unknown

    /// Changes with the vault, so the editors below start over with the settings of the new vault.
    private var scopeID: String { vaultID?.uuidString ?? "-" }

    var body: some View {
        let ollamaURL = settings.ollamaURL(vault: vaultID)
        Section {
            ForEach(settings.apiAgentRows(for: vaultID, ollama: ollama)) { row in
                APIAgentRowView(row: row, vaultID: vaultID).id("\(scopeID)-\(row.id)")
            }
        } header: {
            Text("Agents via API")
        }
        .task(id: ollamaURL) {
            ollama = .unknown
            ollama = await OllamaProbe.live.reachability(of: ollamaURL)
        }
    }
}

/// One row of "Agents via API": the disclosure with the name, the status and the toggle of the panel, and under it
/// the key, the model and (Ollama) the address.
private struct APIAgentRowView: View {
    let row: APIAgentRow
    let vaultID: UUID?
    @Environment(AgentSettingsModel.self) private var settings
    @State private var expanded = false

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            ProviderDetails(kind: row.choice.kind, vaultID: vaultID)
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: row.choice.agentName)
                    APIAgentStatusLine(status: row.status)
                }
                Spacer()
                Toggle(
                    "Show \(row.choice.agentName) in the panel",
                    isOn: Binding(
                        get: { row.isEnabled }, set: { settings.setAPIAgent(row, enabled: $0, for: vaultID) })
                )
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
                .disabled(!row.canToggle)
            }
        }
    }
}

/// "Key saved" with the model, "Key missing", "Running on this Mac" or "Not running", in the badges of
/// `LocalAgentStatusLine`.
private struct APIAgentStatusLine: View {
    let status: APIAgentRow.Status
    @Environment(\.chrome) private var chrome

    var body: some View {
        switch status {
        case .checking:
            Text("Checking…").chromeFont(11.5).foregroundStyle(chrome.muted)
        case .keySaved(let model):
            HStack(spacing: 6) {
                good("Key saved")
                Text(verbatim: model).chromeFont(11.5).foregroundStyle(chrome.muted).lineLimit(1)
                    .truncationMode(.middle)
            }
        case .running:
            good("Running on this Mac")
        case .keyMissing:
            bad("Key missing")
        case .notRunning:
            bad("Not running")
        case .keychainUnavailable:
            Text("The Keychain is not available").chromeFont(11.5).foregroundStyle(chrome.danger)
        }
    }

    private func good(_ text: LocalizedStringKey) -> some View {
        Text(text).chromeFont(11, .semibold).foregroundStyle(chrome.accentText)
            .padding(.horizontal, 6).padding(.vertical, 1)
            .background(Capsule().fill(chrome.accentSoft))
    }

    private func bad(_ text: LocalizedStringKey) -> some View {
        Text(text).chromeFont(11, .semibold).foregroundStyle(chrome.onTint(.danger).dangerText)
            .padding(.horizontal, 6).padding(.vertical, 1)
            .tintedSurface(in: Capsule(), .danger)
    }
}
