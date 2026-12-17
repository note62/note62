import SharedUI
import SwiftUI
import ThemeKit

/// The line under the header of the agent panel that says the vault has rules for agents (`AGENTS.md` in its root) and
/// opens the file (#683). Nothing is shown when the vault has none; the file is the one agents get through the MCP
/// server and in the system prompt of the direct API.
struct AgentRulesStrip: View {
    let session: VaultSession
    @Environment(\.chrome) private var chrome

    var body: some View {
        if session.hasAgentInstructions {
            VStack(spacing: 0) {
                Button {
                    session.open(VaultSession.agentInstructionsPath)
                } label: {
                    HStack(spacing: 6) {
                        AppIconView(.agentInstructions, size: 12).foregroundStyle(chrome.muted)
                            .accessibilityHidden(true)
                        Text("The vault has rules for agents").chromeFont(11).foregroundStyle(chrome.muted)
                        Text(verbatim: VaultSession.agentInstructionsPath).chromeFont(11, .medium)
                            .foregroundStyle(chrome.accent)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 6)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Open AGENTS.md")
                .accessibilityLabel(Text("The vault has rules for agents: open AGENTS.md"))
                chrome.hairline.frame(height: 1)
            }
        }
    }
}
