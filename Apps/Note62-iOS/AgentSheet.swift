import AgentKit
import SharedUI
import SwiftUI
import VaultKit

/// The button in the toolbar of the note that opens the agent from the bottom (docs/09).
struct AgentToolbarButton: View {
    @Environment(AgentSheetHost.self) private var host: AgentSheetHost?
    @State private var showsSheet = false

    var body: some View {
        if let host {
            Button {
                showsSheet = true
            } label: {
                Image(systemName: "sparkles")
            }
            .accessibilityLabel(Text("Agent"))
            .sheet(isPresented: $showsSheet) { AgentSheet(model: host.panel, settings: host.settings) }
        }
    }
}

/// The conversation with the agent over the open note: the transcript, the proposals to approve and the composer.
/// The logic is in `AgentPanelModel`, which the Mac panel uses too; this file only draws it.
struct AgentSheet: View {
    @Bindable var model: AgentPanelModel
    let settings: AgentSettingsModel
    @Environment(\.dismiss) private var dismiss
    @State private var showsSettings = false
    @State private var showsHistory = false

    private var needsSetup: Bool {
        !model.hasConfiguredAgent(.iOS) || model.availability == .needsAPIKey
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
                AgentComposerView(model: model)
            }
            .navigationTitle("Agent")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { providerMenu }
                ToolbarItemGroup(placement: .confirmationAction) {
                    if model.hasHistory {
                        Button {
                            showsHistory = true
                        } label: {
                            Image(systemName: "clock.arrow.circlepath")
                        }
                        .accessibilityLabel(Text("Conversation History"))
                    }
                    Button {
                        model.newConversation()
                    } label: {
                        Image(systemName: "square.and.pencil")
                    }
                    .disabled(model.entries.isEmpty && !model.isRunning)
                    .accessibilityLabel(Text("New Conversation"))
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .sheet(isPresented: $showsHistory) {
            AgentHistorySheet(model: model) { showsHistory = false }
        }
        .sheet(
            isPresented: $showsSettings, onDismiss: { model.conform(to: .iOS) },
            content: {
                AgentSettingsSheet(settings: settings, offersDeviceModel: model.isConfigured(.appleOnDevice))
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
                        Label(choice.displayName, systemImage: "checkmark")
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
                            Label(model.remoteAgentTitle(id), systemImage: "checkmark")
                        } else {
                            Text(model.remoteAgentTitle(id))
                        }
                    }
                }
            }
            if !providers.isEmpty || !remote.isEmpty { Divider() }
            Button("Settings", systemImage: "gearshape") { showsSettings = true }
        } label: {
            if let name = model.remoteAgentName {
                Text(name)
            } else if !model.providerMenuChoices(.iOS).isEmpty || !model.offeredRemoteAgents(.iOS).isEmpty {
                Text(model.provider.displayName)
            } else {
                Image(systemName: "gearshape")
            }
        }
        .accessibilityLabel(Text("Agent Settings"))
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
                Image(systemName: "sparkles").font(.largeTitle).foregroundStyle(.tint).accessibilityHidden(true)
                if case .onDeviceUnavailable(let reason) = model.availability {
                    Text("AI on this device is not available").font(.headline)
                    Text(AgentTexts.reason(reason))
                        .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    Button("Open Agent Settings", action: openSettings).buttonStyle(.borderedProminent)
                } else if needsSetup {
                    Text("Set up an agent").font(.headline)
                    Text(
                        """
                        The agent talks to a provider through its API or to a remote agent on your server. Add an API \
                        key or a remote agent in the settings; keys and tokens are kept in the Keychain of this device.
                        """
                    )
                    .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    Button("Open Agent Settings", action: openSettings).buttonStyle(.borderedProminent)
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
                    Text(note).font(.footnote).foregroundStyle(.tertiary).multilineTextAlignment(.center)
                        .padding(.top, 4)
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
                Text(title).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .padding(.top, 4)
    }

    private var intro: String {
        switch model.emptyIntro {
        case .askSearchDraft: String(localized: "Ask about your notes, search them, or have the agent draft a change.")
        case .askSearch: String(localized: "Ask about your notes or search them.")
        case .askOpenNote: String(localized: "Ask about the open note or the text you selected.")
        }
    }

    private var note: String {
        switch model.emptyNote {
        case .approval:
            String(
                localized:
                    "The agent never changes a note on its own: you approve each change, as the permission level in Settings says."
            )
        case .readOnly: String(localized: "The agent reads and searches your notes and changes nothing.")
        case .answersOnly: String(localized: "This model only answers: it does not change your notes.")
        case .ownTools:
            String(
                localized:
                    // swiftlint:disable:next line_length
                    "This agent may write with its own tools if you allow it. Note62 shows every such change with a diff, and you can undo it."
            )
        case .ownToolsRefused:
            String(
                localized:
                    // swiftlint:disable:next line_length
                    "Note62 refuses this agent’s own requests to write, so it has to propose changes. An agent that writes without asking cannot be stopped: Note62 then shows the change with a diff, and you can undo it."
            )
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
            HStack(alignment: .bottom, spacing: 8) {
                TextField("Ask the agent…", text: $model.draft, axis: .vertical)
                    .lineLimit(1...5)
                    .textFieldStyle(.roundedBorder)
                    .submitLabel(.send)
                    .onSubmit { model.send() }
                    .accessibilityLabel(Text("Message to the agent"))
                Button {
                    if model.isRunning { model.cancel() } else { model.send() }
                } label: {
                    Image(systemName: model.isRunning ? "stop.circle.fill" : "arrow.up.circle.fill")
                        .font(.system(size: 30))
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
        .background(.bar)
    }
}

private struct AgentChip: View {
    let title: String
    let removeLabel: LocalizedStringKey
    let remove: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Text(title).font(.caption.weight(.semibold)).lineLimit(1)
            Button(action: remove) { Image(systemName: "xmark").font(.caption2.weight(.bold)) }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(removeLabel))
        }
        .foregroundStyle(.tint)
        .padding(.horizontal, 10)
        .frame(minHeight: 28)
        .background(.tint.opacity(0.12), in: Capsule())
    }
}
