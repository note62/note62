import AgentKit
import SharedUI
import SwiftUI
import ThemeKit

/// The Agent tab of the right panel (docs/09): the conversation, the proposals with their diffs and the composer.
/// The logic is in `AgentPanelModel`; this file only draws it.
struct AgentPanelView: View {
    let model: AgentPanelModel
    let session: VaultSession
    @Environment(\.openSettings) private var openSettings
    @Environment(\.chrome) private var chrome

    /// Opens the settings window on the Agent tab, not on the tab it showed last.
    private func openAgentSettings() {
        UserDefaults.standard.set(SettingsTab.agent, forKey: SettingsTab.storageKey)
        openSettings()
    }

    var body: some View {
        VStack(spacing: 0) {
            AgentHeader(model: model, session: session) { openAgentSettings() }
            chrome.hairline.frame(height: 1)
            if model.entries.isEmpty {
                AgentEmptyState(model: model) { openAgentSettings() }
            } else {
                AgentTranscript(model: model, session: session) { openAgentSettings() }
            }
            AgentRemoteStatusStrip(model: model) { openAgentSettings() }
            if model.awaitsRecipient { AgentContinueBar(model: model) }
            // A conversation that was taken over still asks for the notice before the first message.
            if !model.entries.isEmpty, model.availability == .needsAccessNotice { AgentAccessNoticeBar(model: model) }
            AgentComposer(model: model)
        }
        .task(id: ObjectIdentifier(model)) {
            // A new vault in the window brings a new model, so the loop starts again for it.
            // The editor does not report a changed selection, so the chips read it a few times a second.
            while !Task.isCancelled {
                model.refreshContext()
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }
}

// MARK: - Access notice

/// The full-access notice above the composer, for a panel that already shows a conversation.
private struct AgentAccessNoticeBar: View {
    let model: AgentPanelModel
    @Environment(\.chrome) private var chrome

    var body: some View {
        VStack(spacing: 0) {
            chrome.hairline.frame(height: 1)
            VStack(alignment: .leading, spacing: 6) {
                Text("Before you start").chromeFont(12, .semibold).foregroundStyle(chrome.text)
                Text(AgentAccessNoticeText.text).chromeFont(11).foregroundStyle(chrome.muted)
                    .fixedSize(horizontal: false, vertical: true)
                Button("I Understand") { model.acknowledgeAccessNotice() }
                    .buttonStyle(AppButtonStyle(.primary, palette: chrome))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
    }
}

// MARK: - Empty state

private struct AgentEmptyState: View {
    let model: AgentPanelModel
    let openSettings: () -> Void
    @Environment(\.chrome) private var chrome

    var body: some View {
        VStack(spacing: 10) {
            Spacer()
            Image(systemName: "sparkles").font(.system(size: 26)).foregroundStyle(chrome.accent)
                .accessibilityHidden(true)
            switch model.availability {
            case .needsAPIKey:
                Text("Add an API key").chromeFont(14, .semibold).foregroundStyle(chrome.text)
                Text(
                    """
                    The agent talks to \(model.provider.displayName) through its API. Your key is kept in the \
                    Keychain and is never written to a file.
                    """
                )
                .chromeFont(11.5).foregroundStyle(chrome.muted).multilineTextAlignment(.center)
                Button("Open Settings…", action: openSettings).controlSize(.regular)
            case .needsIndex:
                Text("Indexing the vault…").chromeFont(14, .semibold).foregroundStyle(chrome.text)
                Text("The agent can search the notes as soon as the index is ready.")
                    .chromeFont(11.5).foregroundStyle(chrome.muted).multilineTextAlignment(.center)
                ProgressView().controlSize(.small)
            case .acpSandboxed:
                Text("Local agents do not run in this build").chromeFont(14, .semibold).foregroundStyle(chrome.text)
                Text(
                    """
                    This build runs in the App Sandbox of the Mac App Store, which does not let an app start other \
                    programs. Use the direct API, or the version of Note62 distributed outside the App Store.
                    """
                )
                .chromeFont(11.5).foregroundStyle(chrome.muted).multilineTextAlignment(.center)
                Button("Use the API") { model.selectBackend(.api) }.controlSize(.regular)
            case .onDeviceUnavailable(let reason):
                Text("AI on this device is not available").chromeFont(14, .semibold).foregroundStyle(chrome.text)
                Text(QuickActionText.reason(reason))
                    .chromeFont(11.5).foregroundStyle(chrome.muted).multilineTextAlignment(.center)
                Button("Use the API") { model.selectBackend(.api) }.controlSize(.regular)
            case .noAgent:
                Text("No agent is set up for this vault").chromeFont(14, .semibold).foregroundStyle(chrome.text)
                Text("Choose an agent or add an API key in the settings. They are kept for each vault separately.")
                    .chromeFont(11.5).foregroundStyle(chrome.muted).multilineTextAlignment(.center)
                Button("Open Settings…", action: openSettings).controlSize(.regular)
            case .acpAgentMissing:
                Text("This agent is not set up").chromeFont(14, .semibold).foregroundStyle(chrome.text)
                Text("Add an agent in the settings or choose another one.")
                    .chromeFont(11.5).foregroundStyle(chrome.muted).multilineTextAlignment(.center)
                Button("Open Settings…", action: openSettings).controlSize(.regular)
            case .needsAccessNotice:
                Text("Before you start").chromeFont(14, .semibold).foregroundStyle(chrome.text)
                Text(AgentAccessNoticeText.text(forRemote: isRemoteAgent))
                    .chromeFont(11.5).foregroundStyle(chrome.muted).multilineTextAlignment(.center)
                Button("I Understand") { model.acknowledgeAccessNotice() }.controlSize(.regular)
            case .ready:
                Text(readyTitle).chromeFont(14, .semibold).foregroundStyle(chrome.text)
                Text(introText)
                    .chromeFont(11.5).foregroundStyle(chrome.muted).multilineTextAlignment(.center)
                VStack(spacing: 6) {
                    ForEach(suggestions, id: \.self) { suggestion in
                        Button(suggestion) {
                            model.draft = suggestion
                            model.send()
                        }
                        .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
                    }
                }
                .padding(.top, 4)
                Text(writeNote)
                    .chromeFont(10.5).foregroundStyle(chrome.faint).multilineTextAlignment(.center)
                    .padding(.top, 4)
            }
            Spacer()
        }
        .padding(.horizontal, 28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// The conversation is with a remote agent (the notice about full access says so).
    private var isRemoteAgent: Bool {
        if case .remote = model.backend { true } else { false }
    }

    private var introText: String {
        switch model.emptyIntro {
        case .askSearchDraft: String(localized: "Ask about your notes, search them, or have the agent draft a change.")
        case .askOpenNote: String(localized: "Ask about the open note or the text you selected.")
        }
    }

    /// The promise of approval holds for the direct API; an ACP agent may also write with its own tools.
    private var writeNote: String {
        switch model.emptyNote {
        case .fullAccess:
            String(
                localized:
                    // swiftlint:disable:next line_length
                    "This agent works with full access: it may read, change and delete files without asking. Note62 shows what it changed in your vault with a diff, and you can undo it."
            )
        case .ownTools:
            String(
                localized:
                    // swiftlint:disable:next line_length
                    "This agent asks you about the requests of its own tools. Note62 shows what changed in your vault with a diff, and you can undo it."
            )
        case .approval:
            String(
                localized:
                    "The agent never changes a note on its own: you approve each change."
            )
        case .answersOnly: String(localized: "This model only answers: it does not change your notes.")
        }
    }

    private var readyTitle: String {
        if let name = model.acpAgentName ?? model.remoteAgentName { return String(localized: "Ask \(name)") }
        if model.backend == .onDevice { return String(localized: "Ask Apple Intelligence") }
        return String(localized: "Ask about your notes")
    }

    private var suggestions: [String] {
        model.emptySuggestions.map { suggestion in
            switch suggestion {
            case .today: String(localized: "What do I have to do today?")
            case .summarizeOpenNote: String(localized: "Summarize the open note")
            case .overdueTasks: String(localized: "Which tasks are overdue?")
            }
        }
    }
}

// MARK: - Transcript

/// A user message, or the run of entries the agent produced in answer to it (one avatar for the whole run).
private enum Block: Identifiable {
    case user(AgentChatEntry)
    case agent(id: Int, [AgentChatEntry])

    var id: Int {
        switch self {
        case .user(let entry): entry.id
        case .agent(let id, _): id
        }
    }

    static func blocks(_ entries: [AgentChatEntry]) -> [Block] {
        var blocks: [Block] = []
        var run: [AgentChatEntry] = []
        func flush() {
            if let first = run.first { blocks.append(.agent(id: first.id, run)) }
            run = []
        }
        for entry in entries {
            if case .user = entry.kind {
                flush()
                blocks.append(.user(entry))
            } else {
                run.append(entry)
            }
        }
        flush()
        return blocks
    }
}

private struct AgentTranscript: View {
    let model: AgentPanelModel
    let session: VaultSession
    let openSettings: () -> Void
    @Environment(\.chrome) private var chrome

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    ForEach(Block.blocks(model.entries)) { block in
                        switch block {
                        case .user(let entry):
                            UserMessage(entry: entry)
                        case .agent(_, let entries):
                            AgentRun(entries: entries, model: model, session: session, openSettings: openSettings)
                        }
                    }
                    if model.isRunning {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("Working…").chromeFont(11).foregroundStyle(chrome.muted)
                        }
                        .padding(.leading, 34)
                        .accessibilityElement(children: .combine)
                    }
                    Color.clear.frame(height: 1).id("bottom")
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 18)
            }
            .onChange(of: model.entries) { proxy.scrollTo("bottom") }
            .onChange(of: model.isRunning) { proxy.scrollTo("bottom") }
            .defaultScrollAnchor(.bottom)
        }
    }
}

private struct UserMessage: View {
    let entry: AgentChatEntry
    @Environment(\.chrome) private var chrome

    var body: some View {
        if case .user(let text, let note, let selection) = entry.kind {
            VStack(alignment: .trailing, spacing: 4) {
                Text(text)
                    .chromeFont(12.5)
                    .foregroundStyle(chrome.background)
                    .textSelection(.enabled)
                    .padding(.horizontal, 13)
                    .padding(.vertical, 10)
                    .background(
                        chrome.text,
                        in: UnevenRoundedRectangle(
                            topLeadingRadius: 14, bottomLeadingRadius: 14, bottomTrailingRadius: 4,
                            topTrailingRadius: 14)
                    )
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.leading, 40)
                if let note {
                    Text(Self.context(note: note, selection: selection))
                        .chromeFont(10.5).foregroundStyle(chrome.muted).lineLimit(1)
                }
            }
        }
    }

    private static func context(note: String, selection: Int?) -> String {
        let name = AgentNames.title(of: note)
        guard let selection else { return String(localized: "Context: \(name)") }
        return String(localized: "Context: \(name), selection of \(selection) characters")
    }
}

private struct AgentRun: View {
    let entries: [AgentChatEntry]
    let model: AgentPanelModel
    let session: VaultSession
    let openSettings: () -> Void
    @Environment(\.chrome) private var chrome

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Circle().fill(chrome.accentSoft).frame(width: 24, height: 24)
                .overlay(Circle().fill(chrome.accent).frame(width: 10, height: 10))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 10) {
                ForEach(model.stepLines(entries)) { item in
                    switch item {
                    case .steps(let row):
                        AgentStepRowView(row: row)
                    case .entry(let entry):
                        EntryView(entry: entry, model: model, session: session, openSettings: openSettings)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct EntryView: View {
    let entry: AgentChatEntry
    let model: AgentPanelModel
    let session: VaultSession
    let openSettings: () -> Void
    @Environment(\.chrome) private var chrome

    var body: some View {
        switch entry.kind {
        case .user, .tool, .toolCall:
            // The tool calls are lines (`AgentStepRowView`), not entries.
            EmptyView()
        case .assistant(let text):
            AgentMessageView(text: text)
        case .proposal(let proposal, let problem, let isBusy):
            ProposalCard(proposal: proposal, problem: problem, isBusy: isBusy, model: model, session: session)
        case .skipped(let path):
            Text("“\(AgentNames.title(of: path))” was left out: it is locked, excluded or missing.")
                .chromeFont(11).foregroundStyle(chrome.muted)
        case .failure(let failure):
            FailureView(
                failure: failure, openSettings: openSettings,
                retry: model.canRetry(failure: entry.id) ? { model.retryLastMessage() } : nil)
        case .notice(let notice):
            Text(Self.text(of: notice)).chromeFont(11).foregroundStyle(chrome.muted)
        case .plan(let items):
            AgentPlanCard(items: items)
        case .permission(let card):
            AgentPermissionCardView(card: card, model: model)
        case .externalChanges(let paths, let rescan):
            AgentExternalChangesCard(paths: paths, rescan: rescan, session: session)
        case .remoteConflicts(let conflicts):
            AgentRemoteConflictsCard(conflicts: conflicts, session: session)
        case .fileChange(let change):
            AgentFileChangeCard(change: change, model: model, session: session)
        }
    }

    private static func text(of notice: AgentNotice) -> String {
        switch notice {
        case .cancelled: String(localized: "Cancelled.")
        case .outputLimit: String(localized: "The answer was cut at the length limit.")
        case .refusal: String(localized: "The model did not answer this request.")
        case .foldersChanged:
            String(localized: "The excluded folders changed, so a new conversation started.")
        case .notesProtected:
            String(localized: "A note was locked, so a new conversation started.")
        case .switchedTo(let name): String(localized: "Switched to \(name)")
        case .permissionChanged:
            String(localized: "The access of the agent changed, so a new conversation started.")
        case .noteNotSaved:
            String(localized: "The open note could not be saved, so the message was not sent.")
        case .readOnlyHistory:
            String(
                localized: "This conversation was saved with other excluded folders, so it is shown for reading only.")
        case .recipientGone(let name):
            String(
                localized: """
                    This conversation was held with \(name), which is no longer in the settings. It is shown for \
                    reading. Choose an agent to continue: only then does it get the earlier messages.
                    """)
        case .freshAgentContext:
            String(
                localized: """
                    The agent gets nothing from this conversation: it starts with a new context, because the earlier \
                    messages may quote a note that is protected now.
                    """)
        case .turnLimit: String(localized: "The agent stopped at its limit of requests in one turn.")
        case .conversationDeleted:
            String(localized: "The conversation was deleted in another window, so a new one started.")
        case .onDeviceFallback(let fallback): QuickActionText.fallback(fallback)
        case .agentChangesUnknown:
            AgentSafetyNoticeText.text(of: notice)
        }
    }
}

private struct FailureView: View {
    let failure: AgentFailure
    let openSettings: () -> Void
    /// Sends the last message again; `nil` when the failure does not offer it.
    let retry: (() -> Void)?
    @Environment(\.chrome) private var chrome

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label {
                Text(message).chromeFont(11.5).foregroundStyle(chrome.dangerText)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(chrome.danger)
            }
            if failure == .missingAPIKey {
                Button("Open Settings…", action: openSettings).controlSize(.small)
            }
            if case .remoteLink(let issue) = failure, issue.needsSettings {
                Button("Open Settings…", action: openSettings)
                    .buttonStyle(AppButtonStyle(.secondary, palette: chrome)).controlSize(.small)
            }
            if let retry {
                Button("Try Again", action: retry)
                    .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
            }
        }
        .padding(10)
        .background(chrome.removedBackground, in: RoundedRectangle(cornerRadius: 10))
        .accessibilityElement(children: .combine)
    }

    private var message: String {
        switch failure {
        case .missingAPIKey: String(localized: "There is no API key. Add one in the settings.")
        case .network(let detail): String(localized: "The connection failed: \(detail)")
        case .api(let status, let detail): String(localized: "The API answered with an error (\(status)): \(detail)")
        case .contextTooLarge:
            String(localized: "The conversation is too long. Start a new one or attach less.")
        case .toolRoundLimit(let rounds):
            String(localized: "The agent used more than \(rounds) rounds of tools and was stopped.")
        case .acpSandboxed:
            String(localized: "Local agents cannot be started from the sandboxed App Store build.")
        case .acpAgentMissing: String(localized: "This agent is no longer in the settings.")
        case .acpLaunch(let detail): String(localized: "The agent could not be started: \(detail)")
        case .acpDisconnected(let detail): String(localized: "The agent stopped: \(detail)")
        case .remoteLink(let issue): RemoteAgentText.issue(issue)
        case .quickAction(let error): QuickActionText.failure(error)
        case .onDevice(let error): QuickActionText.failure(error)
        case .noteNotAvailable: String(localized: "This note is locked or excluded from the agent.")
        case .other(let detail): detail
        }
    }
}

// MARK: - Composer

private struct AgentComposer: View {
    @Bindable var model: AgentPanelModel
    @Environment(\.chrome) private var chrome
    @FocusState private var focused: Bool

    var body: some View {
        let attached = model.attachedContext
        VStack(alignment: .leading, spacing: 8) {
            if attached.currentNote != nil || attached.selection != nil {
                HStack(spacing: 6) {
                    if let note = attached.currentNote {
                        ContextChip(title: AgentNames.title(of: note), removeLabel: "Detach the note") {
                            model.dismissNoteChip()
                        }
                    }
                    if let selection = attached.selection {
                        ContextChip(
                            title: String(localized: "Selection · \(selection.text.count) characters"),
                            removeLabel: "Detach the selection"
                        ) { model.dismissSelectionChip() }
                    }
                }
            }
            if attached.currentNote == nil, model.openNoteIsOffLimits {
                Text("This note is locked or excluded from the agent.")
                    .chromeFont(10.5).foregroundStyle(chrome.muted)
            }
            TextField("Ask the agent…", text: $model.draft, axis: .vertical)
                .textFieldStyle(.plain)
                .chromeFont(12.5)
                .lineLimit(2...6)
                .focused($focused)
                .onSubmit { model.send() }
                .accessibilityLabel(Text("Message to the agent"))
            // The row under the field: what the conversation costs on the left, the model and Send on the right.
            HStack(spacing: 8) {
                if model.usage.totalTokens > 0 {
                    Text("\(model.usage.totalTokens) tokens in this conversation")
                        .chromeFont(10.5).foregroundStyle(chrome.muted).lineLimit(1)
                }
                Spacer(minLength: 0)
                AgentModelBar(model: model)
                Button {
                    if model.isRunning { model.cancel() } else { model.send() }
                } label: {
                    if model.isRunning {
                        Label("Stop", systemImage: "stop.fill")
                    } else {
                        Label("Send", systemImage: "arrow.up")
                    }
                }
                .buttonStyle(AppButtonStyle(model.isRunning ? .secondary : .primary, palette: chrome))
                .disabled(!model.isRunning && !model.canSend)
                .help(model.isRunning ? Text("Stop") : Text("Send"))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(chrome.background, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(chrome.border))
        .padding(.horizontal, 16)
        .padding(.top, 4)
        .padding(.bottom, 16)
    }
}

private struct ContextChip: View {
    let title: String
    let removeLabel: LocalizedStringKey
    let remove: () -> Void
    @Environment(\.chrome) private var chrome

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(chrome.accent).frame(width: 6, height: 6).accessibilityHidden(true)
            Text(title).chromeFont(10.5, .semibold).lineLimit(1)
            Button(action: remove) {
                Image(systemName: "xmark").font(.system(size: 8, weight: .bold))
            }
            .buttonStyle(.plain)
            .help(Text(removeLabel))
            .accessibilityLabel(Text(removeLabel))
        }
        .foregroundStyle(chrome.accentText)
        .padding(.horizontal, 8)
        .frame(height: 22)
        .background(chrome.accentSoft, in: Capsule())
    }
}

enum AgentNames {
    /// The name of a note without folders and `.md`.
    static func title(of path: String) -> String {
        let name = (path as NSString).lastPathComponent
        return name.lowercased().hasSuffix(".md") ? String(name.dropLast(3)) : name
    }
}
