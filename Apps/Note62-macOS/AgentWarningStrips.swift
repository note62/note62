import SharedUI
import SwiftUI
import ThemeKit

/// The warning strip under the header of the agent panel when the agent of the conversation did not get the Note62
/// tools (docs/08, #1041), with the reason. Nothing is shown while it has them or before its session starts.
struct AgentNoteToolsStrip: View {
    let model: AgentPanelModel

    var body: some View {
        if let reason = model.noteToolsMissing {
            AgentWarningStrip(
                title: "The agent has no Note62 tools: it works with the files only.",
                detail: Self.detail(reason))
        }
    }

    private static func detail(_ reason: NoteToolsMissingReason) -> LocalizedStringKey {
        switch reason {
        case .notOffered:
            """
            Note62 could not offer them when the conversation started (the vault had no index yet). A new \
            conversation tries again.
            """
        case .agentCannotUseThem:
            "This agent cannot connect to the Note62 tools."
        case .serverAgent:
            "The server agent works with the files of the server’s copy of the vault."
        }
    }
}

/// The warning strip under the header of the agent panel while the vault has no `AGENTS.md` (#1041): "Create…" opens
/// the wizard, the cross closes the strip for good for this vault (`AgentWizardOffer`); the wizard is still in Settings
/// and the palette.
struct AgentInstructionsStrip: View {
    let session: VaultSession
    @Environment(AppearanceModel.self) private var appearance
    @Environment(\.chrome) private var chrome
    /// Set when the cross is pressed, so the strip disappears at once; the choice itself is stored per vault.
    @State private var closed = false

    var body: some View {
        if !closed, AgentWizardOffer().isShown(for: session) {
            AgentWarningStrip(title: "The vault has no instructions for agents!", detail: nil) {
                Button("Create…") {
                    Task {
                        await AgentInstructionsAction.runWizard(
                            vault: session.vault, session: session, appearance: appearance)
                    }
                }
                .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
                AppIconButton(.close, label: "Do Not Warn Again for This Vault") {
                    AgentWizardOffer().dismiss(vaultID: session.vault.manifest.vaultID)
                    closed = true
                }
            }
        }
    }
}

/// A strip in the warning colour with the alert icon, a text and its actions, over the full width of the panel.
private struct AgentWarningStrip<Actions: View>: View {
    let title: LocalizedStringKey
    let detail: LocalizedStringKey?
    @ViewBuilder var actions: Actions
    @Environment(\.chrome) private var chrome

    var body: some View {
        let tinted = chrome.onTint(.warning)
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 8) {
                AppIconView(.alert, size: 13).foregroundStyle(tinted.warning).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).chromeFont(11, .semibold).foregroundStyle(tinted.text)
                    if let detail {
                        Text(detail).chromeFont(10.5).foregroundStyle(tinted.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
                actions
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
            .tintedSurface(in: Rectangle(), .warning)
            .accessibilityElement(children: .contain)
            ThinDivider(palette: chrome)
        }
    }
}

extension AgentWarningStrip where Actions == EmptyView {
    init(title: LocalizedStringKey, detail: LocalizedStringKey?) {
        self.init(title: title, detail: detail) { EmptyView() }
    }
}
