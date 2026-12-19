import AgentKit
import SharedUI
import SwiftUI
import ThemeKit

/// The agents a conversation can be given to, as the panel offers them: the choices, their titles and whether the
/// program of an ACP agent is on this Mac. Shared by the "+" of the header and the continue bar of the composer.
@MainActor
struct AgentChoiceCatalog {
    let model: AgentPanelModel
    /// The PATH of the login shell once it is read, `nil` before that.
    let searchPath: String?

    var choices: [AgentStartChoice] { model.startChoices(isFound: isFound) }

    func title(_ choice: AgentStartChoice) -> String {
        switch choice {
        case .provider(let provider): ProviderTitle.text(provider)
        case .acp(let id): String(localized: "\(model.acpAgentTitle(id)) · ACP · local")
        case .remote(let id): String(localized: "\(model.remoteAgentTitle(id)) · ACP · remote")
        }
    }

    /// The name of an agent on its own, for a button that starts it.
    func name(_ choice: AgentStartChoice) -> String {
        switch choice {
        case .provider(let provider): ProviderTitle.text(provider)
        case .acp(let id): model.acpAgentTitle(id)
        case .remote(let id): model.remoteAgentTitle(id)
        }
    }

    /// Whether the program of an ACP agent is on this Mac, by the policy of the launcher: the PATH of the login shell,
    /// or the PATH of the app with the usual directories.
    func isFound(_ id: String) -> Bool {
        guard let executable = model.acpExecutable(id) else { return false }
        let path =
            searchPath
            ?? ([ProcessInfo.processInfo.environment["PATH"]].compactMap { $0 }
            + LoginShellPath.fallbackDirectories).joined(separator: ":")
        return LoginShellPath.resolve(executable, searchPath: path) != nil
    }
}

/// The line above the composer of a conversation whose agent is gone from the settings: it is shown for reading, and
/// the menu gives it to another agent (the conversation stays, the new agent gets the earlier messages).
struct AgentContinueBar: View {
    let model: AgentPanelModel
    @Environment(\.chrome) private var chrome
    @State private var searchPath: String?

    var body: some View {
        let catalog = AgentChoiceCatalog(model: model, searchPath: searchPath)
        HStack(spacing: 8) {
            Text("The agent of this conversation is gone.")
                .chromeFont(10.5).foregroundStyle(chrome.muted).lineLimit(2)
            Spacer(minLength: 0)
            Menu("Continue with…") {
                ForEach(catalog.choices, id: \.self) { choice in
                    Button(catalog.title(choice)) { model.continueConversation(with: choice) }
                }
            }
            .menuStyle(.button)
            .buttonStyle(AppButtonStyle(.primary, palette: chrome))
            .fixedSize()
        }
        .padding(.horizontal, 16)
        .padding(.top, 4)
        .task { if !BuildFlavor.isSandboxed { searchPath = await LoginShellPath.read() } }
    }
}
