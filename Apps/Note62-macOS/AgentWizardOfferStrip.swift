import SharedUI
import SwiftUI
import ThemeKit

/// The quiet line under the header of the agent panel that offers the wizard of `AGENTS.md` while the vault has none
/// (#824). The cross closes it for good for this vault (`AgentWizardOffer`); the wizard is still in Settings and the
/// palette.
struct AgentWizardOfferStrip: View {
    let session: VaultSession
    @Environment(\.chrome) private var chrome
    @Environment(AppearanceModel.self) private var appearance
    /// Set when the cross is pressed, so the line disappears at once; the choice itself is stored per vault.
    @State private var closed = false

    var body: some View {
        if !closed, AgentWizardOffer().isShown(for: session) {
            VStack(spacing: 0) {
                HStack(spacing: 6) {
                    AppIconView(.agentInstructions, size: 12).foregroundStyle(chrome.muted)
                        .accessibilityHidden(true)
                    Text("Tell the agent how to behave in this vault").chromeFont(11).foregroundStyle(chrome.muted)
                    Button("Set Up…") {
                        Task {
                            await AgentInstructionsAction.runWizard(
                                vault: session.vault, session: session, appearance: appearance)
                        }
                    }
                    .buttonStyle(AppButtonStyle(.text, palette: chrome))
                    Spacer(minLength: 0)
                    AppIconButton(.close, label: "Do not offer again for this vault") {
                        AgentWizardOffer().dismiss(vaultID: session.vault.manifest.vaultID)
                        closed = true
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 6)
                chrome.hairline.frame(height: 1)
            }
        }
    }
}
