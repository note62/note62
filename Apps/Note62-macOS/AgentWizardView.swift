import AgentKit
import SharedUI
import SwiftUI
import ThemeKit

/// The wizard of `AGENTS.md` (#824): a few questions, all prefilled and all optional. The result is the block of the
/// file that `AgentWizard` writes; the conventions of Note62 are always added to a new file.
struct AgentWizardView: View {
    @State var answers: AgentWizardAnswers
    let folders: [String]
    let updatesExisting: Bool
    let finish: (AgentWizardAnswers?) -> Void
    @Environment(\.chrome) private var chrome

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    TextField("Name", text: $answers.name, prompt: Text("Optional"))
                    LabeledContent("Refers to itself") {
                        AppSegmentedControl(
                            options: [
                                (.feminine, Text("Feminine")), (.masculine, Text("Masculine")),
                                (.neutral, Text("Neutral")),
                            ], selection: $answers.selfReference)
                    }
                    LabeledContent("Tone") {
                        AppSegmentedControl(
                            options: [
                                (.concise, Text("Concise")), (.friendly, Text("Friendly")), (.formal, Text("Formal")),
                            ],
                            selection: $answers.tone)
                    }
                    LabeledContent("Addresses you") {
                        AppSegmentedControl(
                            options: [(.informal, Text("Informally")), (.formal, Text("Formally"))],
                            selection: $answers.address)
                    }
                } header: {
                    Text("Personality")
                }
                Section {
                    LabeledContent("Replies in") {
                        AppSegmentedControl(
                            options: [(.app, Text("Language of the app")), (.user, Text("Language I write in"))],
                            selection: $answers.replyLanguage)
                    }
                } header: {
                    Text("Language")
                }
                Section {
                    Toggle("Delete and move notes only after confirmation", isOn: $answers.confirmDestructive)
                    Toggle("Do not change notes unless asked", isOn: $answers.changeOnlyWhenAsked)
                    Toggle("Work through the Note62 tools (MCP), not the files", isOn: $answers.useNote62Tools)
                    if !folders.isEmpty {
                        DisclosureGroup("Folders not to touch") {
                            ForEach(folders, id: \.self) { folder in
                                Toggle(folder, isOn: binding(for: folder))
                            }
                        }
                    }
                } header: {
                    Text("Caution")
                } footer: {
                    Text(
                        """
                        The rules are instructions for the agent, not a technical lock. An agent can break them. \
                        The conventions of Note62 are always added to a new file.
                        """)
                }
            }
            .formStyle(.grouped)
            HStack {
                if updatesExisting {
                    Text("Only the part made by the wizard is replaced; the rest of the file stays.")
                        .chromeFont(11.5).foregroundStyle(chrome.muted)
                }
                Spacer()
                Button("Cancel") { finish(nil) }
                    .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
                    .keyboardShortcut(.cancelAction)
                Button(updatesExisting ? "Update Instructions" : "Create Instructions") { finish(answers) }
                    .buttonStyle(AppButtonStyle(.primary, palette: chrome))
                    .keyboardShortcut(.defaultAction)
            }
            .padding(12)
        }
        .frame(width: 520, height: 560)
    }

    private func binding(for folder: String) -> Binding<Bool> {
        Binding(
            get: { answers.protectedFolders.contains(folder) },
            set: { on in
                answers.protectedFolders.removeAll { $0 == folder }
                if on { answers.protectedFolders.append(folder) }
            })
    }
}

/// The wizard in the colors of the app theme (light or dark), #848: the window lives outside the SwiftUI scenes, so it
/// gets the model of the look from the caller and builds the palette itself, like the main window.
struct AgentWizardHost: View {
    let appearance: AppearanceModel
    let answers: AgentWizardAnswers
    let folders: [String]
    let updatesExisting: Bool
    let finish: (AgentWizardAnswers?) -> Void
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let active = appearance.active(colorScheme, contrast)
        let chrome = ChromePalette(active).onDialog(cards: true)
        AgentWizardView(answers: answers, folders: folders, updatesExisting: updatesExisting, finish: finish)
            .environment(\.chrome, chrome)
            .background(chrome.background)
            .preferredColorScheme(appearance.preferredColorScheme)
            .tint(active.tint)
    }
}
