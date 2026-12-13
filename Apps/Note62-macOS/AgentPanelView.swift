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

    var body: some View {
        VStack(spacing: 0) {
            AgentHeader(model: model) { openSettings() }
            chrome.hairline.frame(height: 1)
            if model.entries.isEmpty {
                AgentEmptyState(model: model) { openSettings() }
            } else {
                AgentTranscript(model: model, session: session) { openSettings() }
            }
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

// MARK: - Header

private struct AgentHeader: View {
    let model: AgentPanelModel
    let openSettings: () -> Void
    @Environment(\.chrome) private var chrome

    var body: some View {
        HStack(spacing: 8) {
            AgentPicker(model: model, openSettings: openSettings)
            if model.offersModelChoice { AgentModelButton(model: model) }
            Spacer(minLength: 0)
            if model.hasHistory { AgentHistoryButton(model: model) }
            Button {
                model.newConversation()
            } label: {
                Image(systemName: "plus").font(.system(size: 14, weight: .medium))
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(chrome.muted)
            .disabled(model.entries.isEmpty && !model.isRunning)
            .help("New Conversation")
            .accessibilityLabel(Text("New Conversation"))
        }
        .padding(.horizontal, 16)
        .frame(height: 44)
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

    private var introText: String {
        switch model.emptyIntro {
        case .askSearchDraft: String(localized: "Ask about your notes, search them, or have the agent draft a change.")
        case .askSearch: String(localized: "Ask about your notes or search them.")
        case .askOpenNote: String(localized: "Ask about the open note or the text you selected.")
        }
    }

    /// The promise of approval holds for the direct API; an ACP agent may also write with its own tools.
    private var writeNote: String {
        switch model.emptyNote {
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
        case .approval:
            String(
                localized:
                    "The agent never changes a note on its own: you approve each change, as the permission level in Settings says."
            )
        case .readOnly: String(localized: "The agent reads and searches your notes and changes nothing.")
        case .answersOnly: String(localized: "This model only answers: it does not change your notes.")
        }
    }

    private var readyTitle: String {
        if let name = model.acpAgentName { return String(localized: "Ask \(name)") }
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
            Text(Self.markdown(text))
                .chromeFont(12.5)
                .foregroundStyle(chrome.text)
                .lineSpacing(3)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        case .proposal(let proposal, let problem, let isBusy):
            ProposalCard(proposal: proposal, problem: problem, isBusy: isBusy, model: model, session: session)
        case .skipped(let path):
            Text("“\(AgentNames.title(of: path))” was left out: it is locked, excluded or missing.")
                .chromeFont(11).foregroundStyle(chrome.muted)
        case .failure(let failure):
            FailureView(failure: failure, openSettings: openSettings)
        case .notice(let notice):
            Text(Self.text(of: notice)).chromeFont(11).foregroundStyle(chrome.muted)
        case .plan(let items):
            AgentPlanCard(items: items)
        case .permission(let card):
            AgentPermissionCardView(card: card, model: model)
        case .externalChanges(let paths, let rescan):
            AgentExternalChangesCard(paths: paths, rescan: rescan, session: session)
        case .fileChange(let change):
            AgentFileChangeCard(change: change, model: model, session: session)
        }
    }

    /// Inline Markdown (bold, code, links) with the line breaks of the answer.
    private static func markdown(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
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
            String(localized: "The permission level changed, so a new conversation started.")
        case .noteNotSaved:
            String(localized: "The open note could not be saved, so the message was not sent.")
        case .readOnlyHistory:
            String(
                localized: "This conversation was saved with other excluded folders, so it is shown for reading only.")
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
        case .agentWriteRefused, .agentChangesUnknown, .agentModeLeft, .agentModeLoop, .agentNotRestricted:
            agentText(of: notice)
        }
    }

    private static func agentText(of notice: AgentNotice) -> String {
        switch notice {
        case .agentWriteRefused(let reason):
            switch reason {
            case .write:
                String(
                    localized:
                        "A write by the agent’s own tool was refused. At this permission level the agent has to propose changes in Note62."
                )
            case .readOnly:
                String(localized: "A write by the agent’s own tool was refused: the permission level is Read.")
            case .unverifiable:
                String(
                    localized:
                        // swiftlint:disable:next line_length
                        "A request of the agent was refused because Note62 cannot check what it would change. Do it yourself or ask the agent for something simpler."
                )
            case .protected:
                String(
                    localized:
                        // swiftlint:disable:next line_length
                        "A request of the agent that touches a locked note, an excluded folder or the internal folder of the vault, or whose target cannot be checked, was refused."
                )
            }
        case .agentChangesUnknown:
            String(
                localized:
                    // swiftlint:disable:next line_length
                    "The notes could not be compared after the turn, so it is not known whether the agent changed any with its own tools. Check your notes."
            )
        case .agentModeLoop:
            String(localized: "The agent kept leaving its restricted mode, so the turn was cancelled.")
        case .agentModeLeft(let restored):
            if restored {
                String(localized: "The agent left its restricted mode. Note62 put it back.")
            } else {
                String(
                    localized:
                        "The agent left its restricted mode and Note62 could not put it back. Its own tools may change notes."
                )
            }
        case .agentNotRestricted(let name):
            String(
                localized:
                    // swiftlint:disable:next line_length
                    "\(name) could not be put into a mode that does not write. Its own tools may change notes: Note62 shows such changes, and you can undo them."
            )
        default: ""
        }
    }
}

private struct FailureView: View {
    let failure: AgentFailure
    let openSettings: () -> Void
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
            HStack(alignment: .bottom, spacing: 8) {
                TextField("Ask the agent…", text: $model.draft, axis: .vertical)
                    .textFieldStyle(.plain)
                    .chromeFont(12.5)
                    .lineLimit(2...6)
                    .focused($focused)
                    .onSubmit { model.send() }
                    .accessibilityLabel(Text("Message to the agent"))
                Button {
                    if model.isRunning { model.cancel() } else { model.send() }
                } label: {
                    Image(systemName: model.isRunning ? "stop.fill" : "arrow.up")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 32, height: 32)
                        .background(chrome.accent.opacity(model.isRunning || model.canSend ? 1 : 0.4), in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .disabled(!model.isRunning && !model.canSend)
                .help(model.isRunning ? Text("Stop") : Text("Send"))
                .accessibilityLabel(model.isRunning ? Text("Stop") : Text("Send"))
            }
            if model.usage.totalTokens > 0 {
                Text("\(model.usage.totalTokens) tokens in this conversation")
                    .chromeFont(10.5).foregroundStyle(chrome.muted)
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
