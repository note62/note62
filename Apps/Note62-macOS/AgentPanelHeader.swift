import AgentKit
import SharedUI
import SwiftUI
import ThemeKit

/// The header of the agent panel (docs/09): the name of the agent of the conversation on the left, the actions on
/// the right (new conversation, history, save as a note, more). The agent is chosen only when a conversation
/// starts, from the menu of "+", never in the middle of one.
struct AgentHeader: View {
    let model: AgentPanelModel
    let session: VaultSession
    let openSettings: () -> Void
    @Environment(\.chrome) private var chrome
    @State private var saveResult: SaveResult?
    @State private var confirmsDeletion = false

    /// What the last "Save as note" did, for the line under the header.
    private enum SaveResult: Equatable {
        case saved(path: String)
        case locked
        case failed
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Circle().fill(chrome.accent).frame(width: 8, height: 8).accessibilityHidden(true)
                Text(model.currentAgentName).chromeFont(12, .semibold).foregroundStyle(chrome.text).lineLimit(1)
                    .accessibilityLabel(Text("Agent \(model.currentAgentName)"))
                if model.offersModelChoice { AgentModelButton(model: model) }
                Spacer(minLength: 0)
                AgentNewConversationButton(model: model, openSettings: openSettings)
                if model.hasHistory { AgentHistoryButton(model: model) }
                saveButton
                moreMenu
            }
            .padding(.horizontal, 16)
            .frame(height: 44)
            if let saveResult { saveLine(saveResult) }
        }
        .confirmationDialog("Delete this conversation?", isPresented: $confirmsDeletion) {
            Button("Delete Conversation", role: .destructive) { model.deleteCurrentConversation() }
        } message: {
            Text("It is removed from the history. Notes you saved from it stay.")
        }
        .task(id: saveResult) {
            guard saveResult != nil else { return }
            try? await Task.sleep(for: .seconds(8))
            if !Task.isCancelled { saveResult = nil }
        }
    }

    private var saveButton: some View {
        Button(action: save) {
            AgentHeaderIcon(systemName: "square.and.arrow.down")
        }
        .buttonStyle(.plain)
        .foregroundStyle(chrome.muted)
        .disabled(!model.canSaveConversation)
        .help("Save the Conversation as a Note")
        .accessibilityLabel(Text("Save the Conversation as a Note"))
    }

    private var moreMenu: some View {
        Menu {
            Button("Agent Settings…", action: openSettings)
            Divider()
            Button("Delete Conversation…", role: .destructive) { confirmsDeletion = true }
                .disabled(!model.canDeleteCurrentConversation)
        } label: {
            AgentHeaderIcon(systemName: "ellipsis")
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .foregroundStyle(chrome.muted)
        .help("More")
        .accessibilityLabel(Text("More"))
    }

    private func saveLine(_ result: SaveResult) -> some View {
        HStack(spacing: 8) {
            switch result {
            case .saved(let path):
                Image(systemName: "checkmark.circle").foregroundStyle(chrome.accent).accessibilityHidden(true)
                Text("Saved to the Inbox").chromeFont(11).foregroundStyle(chrome.text)
                Button("Open") {
                    session.open(path)
                    saveResult = nil
                }
                .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
            case .locked:
                Text("The Inbox folder is locked, so the conversation was not saved.")
                    .chromeFont(11).foregroundStyle(chrome.dangerText)
            case .failed:
                Text("The conversation could not be saved.").chromeFont(11).foregroundStyle(chrome.dangerText)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
        .accessibilityElement(children: .contain)
    }

    private func save() {
        guard let export = model.conversationExport(at: Date()) else { return }
        let session = session
        Task {
            do {
                let note = try await session.saveConversationToInbox(name: export.name, text: export.text)
                saveResult = .saved(path: note.path)
            } catch QuickCaptureError.locked {
                saveResult = .locked
            } catch {
                saveResult = .failed
            }
        }
    }
}

/// An icon of the header: 28 pt, so every action has the same hit area.
struct AgentHeaderIcon: View {
    let systemName: String

    var body: some View {
        Image(systemName: systemName).font(.system(size: 14, weight: .medium))
            .frame(width: 28, height: 28)
            .contentShape(Rectangle())
    }
}

/// The "+" of the header. With several agents it opens a menu to choose the one of the new conversation, with one it
/// starts with it, with none it leads to the settings (what the empty panel offers too).
struct AgentNewConversationButton: View {
    let model: AgentPanelModel
    let openSettings: () -> Void
    @Environment(\.chrome) private var chrome
    @State private var searchPath: String?

    private var plan: NewConversationPlan { NewConversationPlan(choices: model.startChoices(isFound: isFound)) }

    var body: some View {
        Group {
            switch plan {
            case .needsSetup:
                Button(action: openSettings) { AgentHeaderIcon(systemName: "plus") }
                    .buttonStyle(.plain)
            case .startWith(let choice):
                Button {
                    model.startConversation(with: choice)
                } label: {
                    AgentHeaderIcon(systemName: "plus")
                }
                .buttonStyle(.plain)
                .disabled(model.entries.isEmpty && !model.isRunning && model.isCurrent(choice))
            case .choose(let choices):
                Menu {
                    ForEach(choices, id: \.self) { choice in
                        Button(title(choice)) { model.startConversation(with: choice) }
                    }
                } label: {
                    AgentHeaderIcon(systemName: "plus")
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
            }
        }
        .foregroundStyle(chrome.muted)
        .help("New Conversation")
        .accessibilityLabel(Text("New Conversation"))
        .task { if !BuildFlavor.isSandboxed { searchPath = await LoginShellPath.read() } }
    }

    private func title(_ choice: AgentStartChoice) -> String {
        switch choice {
        case .provider(let provider): ProviderTitle.text(provider)
        case .acp(let id): String(localized: "\(model.acpAgentTitle(id)) · ACP · local")
        case .remote(let id): String(localized: "\(model.remoteAgentTitle(id)) · ACP · remote")
        }
    }

    /// Whether the program of an ACP agent is on this Mac, by the policy of the launcher: the PATH of the login shell,
    /// or the PATH of the app with the usual directories.
    private func isFound(_ id: String) -> Bool {
        guard let executable = model.acpExecutable(id) else { return false }
        let path =
            searchPath
            ?? ([ProcessInfo.processInfo.environment["PATH"]].compactMap { $0 }
            + LoginShellPath.fallbackDirectories).joined(separator: ":")
        return LoginShellPath.resolve(executable, searchPath: path) != nil
    }
}
