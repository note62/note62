import AgentKit
import SharedUI
import SwiftUI
import VaultKit

// The settings of the agent that belong to the open vault (docs/09): the rules of the vault, the folders the agent
// never sees and how long conversations are kept. The values are those of the Mac, kept per vault on this device.

// MARK: - Vault rules

/// "Vault Rules": the wizard of `AGENTS.md` and the file itself, which agents follow (docs/08).
struct AgentVaultRulesSection: View {
    let session: VaultSession
    /// Closes the sheets of the agent and shows the note.
    let openNote: (String) -> Void
    /// The sheet pushes the wizard (a destination inside a lazy list would be ignored).
    @Binding var showsWizard: Bool

    private var exists: Bool { session.hasAnyAgentInstructions }

    var body: some View {
        Section {
            ActionButton(title: "Set Up Agent Instructions…") { showsWizard = true }
            ActionButton(title: "Edit Agent Instructions") {
                switch AgentInstructionsFile.editAction(in: session.vault) {
                case .open(let path): openNote(path)
                case .create: showsWizard = true
                }
            }
        } header: {
            Text("Vault Rules")
        } footer: {
            if exists {
                Text("The vault has the file AGENTS.md. Edit it like any note; agents get its text.")
            } else {
                Text(
                    """
                    Creates AGENTS.md in the vault with the conventions of Note62 (tasks, callouts, links, tags, folders). \
                    Agents follow it; an existing file is never replaced.
                    """)
            }
        }
    }
}

/// The wizard of `AGENTS.md`: the questions of the Mac (`AgentWizardAnswers`), all prefilled and all optional.
struct AgentWizardForm: View {
    let session: VaultSession
    let openNote: (String) -> Void
    @State private var answers = AgentWizardAnswers()
    @State private var updatesExisting = false
    @State private var loaded = false
    @State private var confirmsAppend = false
    @State private var failure: String?

    private var folders: [String] { session.allFolders.filter { !$0.hasPrefix(".") } }

    var body: some View {
        Form {
            personality
            Section("Language") {
                Picker("Replies in", selection: $answers.replyLanguage) {
                    Text("Language of the app").tag(AgentWizardAnswers.ReplyLanguage.app)
                    Text("Language I write in").tag(AgentWizardAnswers.ReplyLanguage.user)
                }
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
            Section {
                ActionButton(title: updatesExisting ? "Update Instructions" : "Create Instructions") {
                    write(allowAppend: false)
                }
            } footer: {
                if updatesExisting {
                    Text("Only the part made by the wizard is replaced; the rest of the file stays.")
                }
            }
        }
        .flatForm()
        .navigationTitle("Agent Instructions")
        .flatBar()
        .navigationBarTitleDisplayMode(.inline)
        .onAppear(perform: load)
        .confirmationDialog(
            "Add the part of the wizard to AGENTS.md?", isPresented: $confirmsAppend, titleVisibility: .visible
        ) {
            Button("Add") { write(allowAppend: true) }
        } message: {
            Text(
                """
                The file AGENTS.md has text of its own. The part made by the wizard will be added at its end; the rest \
                stays as it is.
                """)
        }
        .alert(
            "Agent instructions were not changed",
            isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(failure ?? "")
        }
    }

    private var personality: some View {
        Section("Personality") {
            TextField("Name", text: $answers.name, prompt: Text("Name (optional)"))
            Picker("Refers to itself", selection: $answers.selfReference) {
                Text("Feminine").tag(AgentWizardAnswers.SelfReference.feminine)
                Text("Masculine").tag(AgentWizardAnswers.SelfReference.masculine)
                Text("Neutral").tag(AgentWizardAnswers.SelfReference.neutral)
            }
            Picker("Tone", selection: $answers.tone) {
                Text("Concise").tag(AgentWizardAnswers.Tone.concise)
                Text("Friendly").tag(AgentWizardAnswers.Tone.friendly)
                Text("Formal").tag(AgentWizardAnswers.Tone.formal)
            }
            Picker("Addresses you", selection: $answers.address) {
                Text("Informally").tag(AgentWizardAnswers.Address.informal)
                Text("Formally").tag(AgentWizardAnswers.Address.formal)
            }
        }
    }

    private func binding(for folder: String) -> Binding<Bool> {
        Binding(
            get: { answers.protectedFolders.contains(folder) },
            set: { on in
                answers.protectedFolders.removeAll { $0 == folder }
                if on { answers.protectedFolders.append(folder) }
            })
    }

    private func load() {
        guard !loaded else { return }
        let current = AgentWizard.currentAnswers(in: session.vault)
        answers = current.answers ?? AgentWizardAnswers()
        updatesExisting = current.hasFile
        loaded = true
    }

    private func write(allowAppend: Bool) {
        do {
            let outcome = try session.vault.writeAgentInstructions(
                answers, languageCode: Bundle.main.preferredLocalizations.first, allowAppend: allowAppend)
            switch outcome {
            case .needsConfirmation: confirmsAppend = true
            case .untouched:
                failure = String(
                    localized:
                        """
                        The file AGENTS.md is locked, changed meanwhile or the markers of the wizard in it are damaged. \
                        It was left as it is.
                        """)
            case .created, .updated:
                Task {
                    await session.openWritten(AgentInstructionsFile.agentsName)
                    openNote(AgentInstructionsFile.agentsName)
                }
            }
        } catch {
            failure = error.localizedDescription
        }
    }
}

// MARK: - Privacy

/// What the agent sees and where the data goes, and the folders it never sees.
struct AgentPrivacySection: View {
    let settings: AgentSettingsModel
    let session: VaultSession
    @State private var folderField = ""

    private var vaultID: UUID { session.vault.id }
    private var folders: [String] { settings.settings(for: vaultID).excludedFolders }

    var body: some View {
        Section {
            if folders.isEmpty {
                Text("No folders are excluded.").foregroundStyle(.secondary)
            }
            ForEach(folders, id: \.self) { folder in
                Label(folder, icon: session.folderIcon(atPath: folder))
            }
            .onDelete { offsets in
                for folder in offsets.map({ folders[$0] }) { settings.removeExcludedFolder(folder, for: vaultID) }
            }
            HStack {
                TextField("Folder", text: $folderField)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .onSubmit(addFolder)
                ActionButton(title: "Add Folder", action: addFolder)
                    .disabled(folderField.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        } header: {
            Text("Privacy")
        } footer: {
            Text(
                """
                The agent sees the notes it reads with its tools, and the note and the selection you attach to a \
                message. With the direct API they go to the provider you chose; a remote agent and its provider get \
                what the agent reads. Locked notes and the folders above are never sent.

                Note62 cannot influence two things: a remote agent may keep its own record of its sessions on the \
                server, and a provider of the direct API may keep what it receives, by its own rules. Deleting a \
                conversation here deletes only the copy of Note62.
                """)
        }
    }

    private func addFolder() {
        if settings.addExcludedFolder(folderField, for: vaultID) { folderField = "" }
    }
}

// MARK: - Conversations

/// How long the saved conversations are kept; older ones are deleted when the history is read (docs/08). Deleting
/// them by hand is in the history of the sheet.
struct AgentConversationsSection: View {
    let settings: AgentSettingsModel
    let vaultID: UUID

    var body: some View {
        Section {
            Picker(
                "Keep conversations",
                selection: Binding(
                    get: { settings.settings(for: vaultID).historyRetentionDays },
                    set: { settings.setHistoryRetention(days: $0, for: vaultID) })
            ) {
                ForEach(AgentSettings.retentionChoices, id: \.self) { days in
                    Text(label(days)).tag(days)
                }
            }
        } header: {
            Text("Conversations")
        } footer: {
            Text(
                """
                Conversations are saved on this device only, outside the vault: they are not synchronized and not part \
                of a copy of the vault. A conversation that held a note you protect with a password later is encrypted \
                and shows as a locked conversation.
                """)
        }
    }

    private func label(_ days: Int) -> String {
        switch days {
        case 0: String(localized: "Forever")
        case 7: String(localized: "7 days")
        case 30: String(localized: "30 days")
        case 90: String(localized: "90 days")
        case 365: String(localized: "1 year")
        default: String(localized: "\(days) days")
        }
    }
}
