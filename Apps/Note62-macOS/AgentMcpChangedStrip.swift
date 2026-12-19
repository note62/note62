import SharedUI
import SwiftUI
import ThemeKit

/// The strip under the header of the Agent tab while the running conversation started with an older MCP
/// configuration (#872): the session keeps what it was given, so the change applies from a new conversation. Nothing
/// is ended by itself; the button starts the new conversation.
struct AgentMcpChangedStrip: View {
    let model: AgentPanelModel
    @Environment(\.chrome) private var chrome
    @Environment(McpServerModel.self) private var mcp

    var body: some View {
        content
            .onAppear { model.mcpConfigurationChanged() }
            .onChange(of: mcp.configurationRevision) { model.mcpConfigurationChanged() }
    }

    @ViewBuilder private var content: some View {
        if model.mcpConfigurationStale {
            VStack(spacing: 0) {
                HStack(spacing: 6) {
                    AppIconView(.info, size: 12).foregroundStyle(chrome.muted).accessibilityHidden(true)
                    Text("MCP settings changed – applies in a new conversation")
                        .chromeFont(11).foregroundStyle(chrome.muted)
                        .lineLimit(2)
                    Spacer(minLength: 0)
                    Button("New Conversation") { model.newConversation() }
                        .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 6)
                chrome.hairline.frame(height: 1)
            }
        }
    }
}
