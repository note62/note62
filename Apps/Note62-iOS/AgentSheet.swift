import AgentKit
import SharedUI
import SwiftUI
import VaultKit

/// The button in a toolbar that opens the agent (docs/09): beside the note on a wide iPad, otherwise from the bottom.
/// The sheet belongs to the window, not to the button: the button may leave the toolbar while the sheet is up.
struct AgentToolbarButton: View {
    @Environment(SidePanelModel.self) private var panel: SidePanelModel?

    var body: some View {
        if let panel {
            Button {
                panel.toggle(.agent)
            } label: {
                AppIconView(.agent)
            }
            .accessibilityLabel(Text("Agent"))
        }
    }
}

/// The conversation with the agent over the open note: the transcript, the proposals to approve and the composer.
/// The logic is in `AgentPanelModel`, which the Mac panel uses too; this file only draws it.
struct AgentSheet: View {
    @Bindable var model: AgentPanelModel
    let settings: AgentSettingsModel
    let session: VaultSession
    /// Beside the note there is nothing to be done with: the panel has its own button that hides it.
    var isInPanel = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openAgentNote) private var openNote
    @State private var showsSettings = false
    @State private var showsHistory = false
    /// The rename dialog of a suggested title.
    @State private var rename: RefactorModel?

    private var needsSetup: Bool {
        !model.hasConfiguredAgent(.iOS) || model.availability == .notStarted
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if model.entries.isEmpty {
                    AgentEmptyView(model: model, needsSetup: needsSetup) { showsSettings = true }
                } else {
                    AgentTranscriptView(model: model)
                }
                AgentRemoteStatusStrip(model: model) { showsSettings = true }
                AgentComposerView(model: model) { path, name in
                    guard let dialog = session.renameModel(for: path) else { return false }
                    dialog.name = name
                    rename = dialog
                    return true
                }
            }
            .clearPageOnColoredPanel()
            .navigationTitle("Agent")
            .flatBar()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                FlatToolbarItem(placement: .cancellationAction) { providerMenu }
                FlatToolbarItemGroup(placement: .confirmationAction) {
                    if model.hasHistory {
                        Button {
                            showsHistory = true
                        } label: {
                            AppIconView(.historyRestore)
                        }
                        .accessibilityLabel(Text("Conversation History"))
                    }
                    Button {
                        model.newConversation()
                    } label: {
                        AppIconView(.newNote)
                    }
                    .disabled(model.entries.isEmpty && !model.isRunning)
                    .accessibilityLabel(Text("New Conversation"))
                    if !isInPanel { Button("Done") { dismiss() } }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .flatSheet()
        .presentationDragIndicator(.visible)
        .refactorSheet($rename, in: session)
        .sheet(isPresented: $showsHistory) {
            AgentHistorySheet(model: model) { showsHistory = false }
                .onDialogPalette().dialogOfColoredPanel()
        }
        .sheet(
            isPresented: $showsSettings, onDismiss: { model.conform(to: .iOS) },
            content: {
                AgentSettingsSheet(settings: settings, session: session) { path in
                    // Beside the note nothing else takes these settings away.
                    if isInPanel { showsSettings = false }
                    openNote(path)
                }
                .onDialogPalette().dialogOfColoredPanel()
            }
        )
        .task {
            await settings.refreshAllKeys()
            model.conform(to: .iOS)
        }
        // The conversation the vault had last is offered in the empty sheet, also after the app was closed.
        .task { await model.refreshHistory() }
        .task(id: ObjectIdentifier(model)) {
            // The editor does not report a changed selection, so the chips read it a few times a second.
            while !Task.isCancelled {
                model.refreshContext()
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }

    /// The agent of the conversation: the providers of the API and the remote agents; the settings are always in the
    /// menu, so keys can be replaced or removed and remote agents added.
    private var providerMenu: some View {
        Menu {
            let providers = model.providerMenuChoices(.iOS)
            let remote = model.offeredRemoteAgents(.iOS)
            ForEach(providers, id: \.self) { choice in
                Button {
                    model.selectProvider(choice)
                } label: {
                    if model.isSelected(choice) {
                        Label(choice.displayName, icon: .check)
                    } else {
                        Text(choice.displayName)
                    }
                }
            }
            if !providers.isEmpty && !remote.isEmpty { Divider() }
            ForEach(remote, id: \.self) { choice in
                if case .remote(let id) = choice {
                    Button {
                        model.selectBackend(choice)
                    } label: {
                        if model.backend == choice {
                            Label(model.remoteAgentTitle(id), icon: .check)
                        } else {
                            Text(model.remoteAgentTitle(id))
                        }
                    }
                }
            }
            if model.offersModelChoice(.iOS) { AgentModelMenuSections(model: model) }
            if !providers.isEmpty || !remote.isEmpty || model.offersModelChoice(.iOS) { Divider() }
            Button("Settings", icon: .settings) { showsSettings = true }
        } label: {
            if let name = model.remoteAgentName {
                Text(name)
            } else if !model.providerMenuChoices(.iOS).isEmpty || !model.offeredRemoteAgents(.iOS).isEmpty {
                Text(model.provider.displayName)
            } else {
                AppIconView(.settings)
            }
        }
        .accessibilityLabel(Text("Agent Settings"))
    }
}

/// The model and the effort of the direct API (docs/08, "Model a úsilí"), with a check at the chosen one. A model of
/// the settings that is not in the built-in list is listed too.
private struct AgentModelMenuSections: View {
    let model: AgentPanelModel

    var body: some View {
        Divider()
        Section("Model") {
            ForEach(model.modelOptions) { option in
                Toggle(isOn: choice(option.id == model.selectedModel) { model.selectModel(option.id) }) {
                    Text(verbatim: AgentSettingsModel.displayName(ofModel: option.id))
                }
            }
        }
        if model.effortLevels.count > 1, let effort = model.selectedEffort {
            Section("Effort") {
                ForEach(model.effortLevels, id: \.self) { level in
                    Toggle(isOn: choice(level == effort) { model.selectEffort(level) }) { Text(name(of: level)) }
                }
            }
        }
    }

    private func choice(_ isChosen: Bool, _ select: @escaping () -> Void) -> Binding<Bool> {
        Binding(get: { isChosen }, set: { if $0 { select() } })
    }

    private func name(of effort: AgentEffort) -> String {
        switch effort {
        case .low: String(localized: "Low")
        case .medium: String(localized: "Medium")
        case .high: String(localized: "High")
        case .xhigh: String(localized: "Extra High")
        case .max: String(localized: "Max")
        }
    }
}

// MARK: - Empty state

private struct AgentEmptyView: View {
    let model: AgentPanelModel
    let needsSetup: Bool
    let openSettings: () -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 10) {
                AppIconView(.agent, size: 39.5).foregroundStyle(.tint).accessibilityHidden(true)
                if needsSetup {
                    Text("Set up an agent").font(.headline)
                    Text(
                        """
                        The agent talks to a provider through its API or to a remote agent on your server. Add an API \
                        key or a remote agent in the settings; keys and tokens are kept in the Keychain of this device.
                        """
                    )
                    .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    ActionButton(title: "Open Agent Settings", kind: .primary, action: openSettings)
                } else if model.availability == .needsIndex {
                    Text("Indexing the vault…").font(.headline)
                    Text("The agent can search the notes as soon as the index is ready.")
                        .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    ProgressView()
                } else {
                    Text("Ask about your notes").font(.headline)
                    Text(intro).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    ForEach(model.emptySuggestions, id: \.self) { suggestion in
                        Button(text(of: suggestion)) {
                            model.draft = text(of: suggestion)
                            model.send()
                        }
                        .buttonStyle(.bordered)
                    }
                    if let latest = model.latestConversation { continueButton(latest) }
                    if let note {
                        Text(note).font(.footnote).foregroundStyle(.tertiary).multilineTextAlignment(.center)
                            .padding(.top, 4)
                    }
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity)
        }
    }

    /// Goes on with the conversation the vault had last (the history is kept on the device, docs/08).
    private func continueButton(_ latest: AgentHistoryItem) -> some View {
        VStack(spacing: 4) {
            Button("Continue the Last Conversation") { model.resumeLatestConversation() }
                .buttonStyle(.bordered)
            if case .conversation(let title, _) = latest.content {
                Text(title).font(.caption).foregroundStyle(.secondary).lineLimitForTextSize()
            }
        }
        .padding(.top, 4)
    }

    private var intro: String {
        switch model.emptyIntro {
        case .askSearchDraft: String(localized: "Ask about your notes, search them, or have the agent draft a change.")
        }
    }

    private var note: String? {
        switch model.emptyNote {
        case .writesDirectly:
            String(
                localized:
                    "The agent changes your notes by itself, without asking. You see each change in the conversation."
            )
        case nil: nil
        }
    }

    private func text(of suggestion: AgentSuggestion) -> String {
        switch suggestion {
        case .today: String(localized: "What do I have to do today?")
        case .summarizeOpenNote: String(localized: "Summarize the open note")
        case .overdueTasks: String(localized: "Which tasks are overdue?")
        }
    }
}

// MARK: - Composer

private struct AgentComposerView: View {
    @Bindable var model: AgentPanelModel
    let onTitle: @MainActor (_ path: String, _ name: String) -> Bool
    @Environment(\.isOnColoredPanel) private var isOnColoredPanel

    var body: some View {
        let attached = model.attachedContext
        VStack(alignment: .leading, spacing: 8) {
            if attached.currentNote != nil || attached.selection != nil {
                HStack(spacing: 6) {
                    if let note = attached.currentNote {
                        AgentChip(title: AgentNames.title(of: note), removeLabel: "Detach the note") {
                            model.dismissNoteChip()
                        }
                    }
                    if let selection = attached.selection {
                        AgentChip(
                            title: String(localized: "Selection · \(selection.text.count) characters"),
                            removeLabel: "Detach the selection"
                        ) { model.dismissSelectionChip() }
                    }
                }
            }
            if attached.currentNote == nil, model.openNoteIsOffLimits {
                Text("This note is locked or excluded from the agent.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            AgentAttachmentChips(model: model)
            HStack(alignment: .bottom, spacing: 8) {
                AgentAttachButton(model: model)
                AgentQuickActionsMenu(model: model, onTitle: onTitle)
                TextField("Ask the agent…", text: $model.draft, axis: .vertical)
                    .lineLimit(1...5)
                    .textFieldStyle(.roundedBorder)
                    .submitLabel(.send)
                    .onSubmit { model.send() }
                    .accessibilityLabel(Text("Message to the agent"))
                Button {
                    if model.isRunning { model.cancel() } else { model.send() }
                } label: {
                    AppIconView(model.isRunning ? .stopCircle : .send, size: 33).prominentIcon(!model.isRunning)
                }
                .disabled(!model.isRunning && !model.canSend)
                .accessibilityLabel(model.isRunning ? Text("Stop") : Text("Send"))
            }
            if model.usage.totalTokens > 0 {
                Text("\(model.usage.totalTokens) tokens in this conversation")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(isOnColoredPanel ? AnyShapeStyle(.clear) : AnyShapeStyle(.bar))
    }
}

private struct AgentChip: View {
    let title: String
    let removeLabel: LocalizedStringKey
    let remove: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Text(title).font(.caption.weight(.semibold)).lineLimitForTextSize()
            Button(action: remove) { AppIconView(.close, size: 13) }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(removeLabel))
        }
        .foregroundStyle(.tint)
        .padding(.horizontal, 10)
        .frame(minHeight: 28)
        .background(.tint.opacity(0.12), in: Capsule())
    }
}
