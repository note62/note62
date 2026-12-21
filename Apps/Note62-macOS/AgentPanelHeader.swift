import AgentKit
import SharedUI
import SwiftUI
import ThemeKit
import VaultKit

/// The header of the agent panel (docs/09, #1041): the agent of the conversation as a picker on the left (switching
/// keeps the conversation and hands it to the new agent), four icon buttons on the right: new conversation (with the
/// same agent), history, save as a note and the agent settings.
struct AgentHeader: View {
    let model: AgentPanelModel
    let session: VaultSession
    let openSettings: () -> Void
    @Environment(\.chrome) private var chrome
    @State private var saveResult: SaveResult?
    @State private var isSaving = false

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
                    AgentPicker(model: model)
                } else {
                    Text("Agent").chromeFont(12, .semibold).foregroundStyle(chrome.text).lineLimit(1)
                }
                Spacer(minLength: 0)
                AppIconButton(.add, label: "New Conversation") { model.startNewConversation() }
                    .disabled(!model.canStartNewConversation)
                AgentHistoryButton(model: model)
                    .disabled(!model.hasHistory)
                AppIconButton(.save, label: "Save the Conversation as a Note", action: save)
                    .disabled(!model.canSaveConversation || isSaving)
                AppIconButton(.settings, label: "Agent Settings", action: openSettings)
            }
            .padding(.horizontal, 16)
            .frame(height: 44)
            if let saveResult { saveLine(saveResult) }
        }
        .task(id: saveResult) {
            guard saveResult != nil else { return }
            try? await Task.sleep(for: .seconds(8))
            if !Task.isCancelled { saveResult = nil }
        }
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

/// The agent of the conversation as a picker (#1041): the enabled agents in the groups "On this Mac", "Via API" and
/// "On the server". Choosing another one continues the same conversation with it (`AgentPanelModel.switchAgent`).
private struct AgentPicker: View {
    let model: AgentPanelModel
    @State private var searchPath: String?

    var body: some View {
        let catalog = AgentChoiceCatalog(model: model, searchPath: searchPath)
        let sections = model.pickerSections(isFound: catalog.isFound).map { section in
            AppPopup<AgentStartChoice>.Section(
                title: Text(section.group.title),
                options: section.choices.map { (value: $0, title: Text(verbatim: model.pickerLabel($0))) })
        }
        AppPopup(
            sections: sections,
            selection: Binding(get: { model.currentChoice }, set: { model.switchAgent(to: $0) }),
            label: Text(verbatim: model.currentAgentLabel), kind: .text, fixedWidth: false
        )
        .help("Agent: \(model.currentAgentLabel)")
        .accessibilityLabel(Text("Agent: \(model.currentAgentLabel)"))
        .task { if !BuildFlavor.isSandboxed { searchPath = await LoginShellPath.read() } }
    }
}
