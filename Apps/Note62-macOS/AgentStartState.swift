import AgentKit
import SharedUI
import SwiftUI
import ThemeKit

/// The empty panel while the agent of the vault is set up but does not run (docs/08, "Prázdné stavy panelu", #902): it
/// says so and starts the agent used last (or the only one) with one button, or offers a menu when more agents are
/// set up and none was used yet. An agent whose program is not found is reported as not set up, with the way to the settings.
struct AgentStartState: View {
    let model: AgentPanelModel
    let openSettings: () -> Void
    @Environment(\.chrome) private var chrome
    @State private var searchPath: String?

    var body: some View {
        let catalog = AgentChoiceCatalog(model: model, searchPath: searchPath)
        Group {
            switch model.startOffer(isFound: catalog.isFound) {
            case .start(let choice):
                notRunningText
                Button("Start \(catalog.name(choice))") { model.startConversation(with: choice) }
                    .buttonStyle(AppButtonStyle(.primary, palette: chrome))
            case .choose(let choices):
                notRunningText
                Menu("Start an Agent…") {
                    ForEach(choices, id: \.self) { choice in
                        Button(catalog.title(choice)) { model.startConversation(with: choice) }
                    }
                }
                .menuStyle(.button)
                .buttonStyle(AppButtonStyle(.primary, palette: chrome))
                .fixedSize()
            case .missing:
                AgentMissingState(openSettings: openSettings)
            }
        }
        .task { if !BuildFlavor.isSandboxed { searchPath = await LoginShellPath.read() } }
    }

    @ViewBuilder private var notRunningText: some View {
        Text("The agent is not running").chromeFont(14, .semibold).foregroundStyle(chrome.text)
        Text("Start it to ask about your notes, search them, or have it draft a change.")
            .chromeFont(11.5).foregroundStyle(chrome.muted).multilineTextAlignment(.center)
    }
}

/// The agent of the panel is not in the settings or its program is not on this Mac.
struct AgentMissingState: View {
    let openSettings: () -> Void
    @Environment(\.chrome) private var chrome

    var body: some View {
        Text("This agent is not set up").chromeFont(14, .semibold).foregroundStyle(chrome.text)
        Text("Add an agent in the settings or choose another one.")
            .chromeFont(11.5).foregroundStyle(chrome.muted).multilineTextAlignment(.center)
        Button("Open Settings…", action: openSettings)
            .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
    }
}
