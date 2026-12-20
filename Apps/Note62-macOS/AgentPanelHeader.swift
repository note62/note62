import AgentKit
import SharedUI
import SwiftUI
import ThemeKit
import VaultKit

/// The header of the agent panel (docs/09): the name of the agent of the conversation on the left, the actions on
/// the right (new conversation, history, save as a note, more). The agent is chosen only when a conversation
/// starts, from the menu of "+", never in the middle of one.
struct AgentHeader: View {
    let model: AgentPanelModel
    let session: VaultSession
    let openSettings: () -> Void
    @Environment(\.chrome) private var chrome
    @State private var saveResult: SaveResult?
    @State private var isSaving = false
    @State private var confirmsDeletion = false

    /// What the last "Save as note" did, for the line under the header.
    private enum SaveResult: Equatable {
        case saved(path: String)
        case locked
        case excluded(folder: String)
        case invalid(folder: String)
        case failed
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                if model.showsAgentIdentity {
                    Circle().fill(chrome.accent).frame(width: 8, height: 8).accessibilityHidden(true)
                    Text(model.currentAgentName).chromeFont(12, .semibold).foregroundStyle(chrome.text).lineLimit(1)
                        .accessibilityLabel(Text("Agent \(model.currentAgentName)"))
                } else {
                    Text("Agent").chromeFont(12, .semibold).foregroundStyle(chrome.text).lineLimit(1)
                }
                noteToolsBadge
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

    /// Whether the agent of this conversation got the MCP server of Note62 (docs/08): shown once its session exists.
    @ViewBuilder private var noteToolsBadge: some View {
        if let hasTools = model.hasNoteTools {
            HStack(spacing: 4) {
                AppIconView(.tools, size: 11).accessibilityHidden(true)
                Text(hasTools ? "Note62 tools" : "No Note62 tools").chromeFont(11).lineLimit(1)
            }
            .foregroundStyle(hasTools ? chrome.accent : chrome.muted)
            .help(
                hasTools
                    ? "The agent can use the Note62 tools (search, read notes, tasks)."
                    : """
                    This conversation has no Note62 tools: the vault had no index yet when it started, or this agent \
                    cannot get them. A new conversation tries again.
                    """
            )
        }
    }

    private var saveButton: some View {
        AppIconButton(.save, label: "Save the Conversation as a Note", action: save)
            .disabled(!model.canSaveConversation || isSaving)
    }

    private var moreMenu: some View {
        Menu {
            Button("Agent Settings…", action: openSettings)
            Divider()
            Button("Delete Conversation…", role: .destructive) { confirmsDeletion = true }
                .disabled(!model.canDeleteCurrentConversation)
        } label: {
            AgentHeaderIcon(icon: .more)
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
                AppIconView(.checkCircle).foregroundStyle(chrome.accent).accessibilityHidden(true)
                Text("Saved to “\(VaultPath.parent(of: path))”").chromeFont(11).foregroundStyle(chrome.text)
                    .lineLimit(2)
                Button("Open") {
                    session.open(path)
                    saveResult = nil
                }
                .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
            case .locked:
                Text("The folder for the agent’s notes is locked, so the conversation was not saved.")
                    .chromeFont(11).foregroundStyle(chrome.dangerText)
            case .excluded(let folder):
                Text("The folder “\(folder)” is excluded from the agent, so the conversation was not saved.")
                    .chromeFont(11).foregroundStyle(chrome.dangerText)
            case .invalid(let folder):
                Text("The folder “\(folder)” for the agent’s notes is not valid, so the conversation was not saved.")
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
        guard model.canSaveConversation, !isSaving else { return }
        isSaving = true
        let session = session
        Task {
            defer { isSaving = false }
            do {
                guard let note = try await model.saveConversation(to: session, at: Date()) else { return }
                saveResult = .saved(path: note.path)
            } catch QuickCaptureError.locked {
                saveResult = .locked
            } catch AgentOutputError.excludedFolder(let folder) {
                saveResult = .excluded(folder: folder)
            } catch AgentOutputError.invalidFolder(let folder) {
                saveResult = .invalid(folder: folder)
            } catch {
                saveResult = .failed
            }
        }
    }
}

/// An icon of the header: 28 pt, so every action has the same hit area.
struct AgentHeaderIcon: View {
    let icon: AppIcon

    var body: some View {
        AppIconView(icon, size: 15.5)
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

    private var catalog: AgentChoiceCatalog { AgentChoiceCatalog(model: model, searchPath: searchPath) }
    private var plan: NewConversationPlan { NewConversationPlan(choices: catalog.choices) }

    var body: some View {
        Group {
            switch plan {
            case .needsSetup:
                AppIconButton(.add, label: "New Conversation", action: openSettings)
            case .startWith(let choice):
                AppIconButton(.add, label: "New Conversation") { model.startConversation(with: choice) }
                    .disabled(
                        model.isAgentRunning && model.entries.isEmpty && !model.isRunning && model.isCurrent(choice))
            case .choose(let choices):
                Menu {
                    ForEach(choices, id: \.self) { choice in
                        Button(catalog.title(choice)) { model.startConversation(with: choice) }
                    }
                } label: {
                    AgentHeaderIcon(icon: .add)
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
}
