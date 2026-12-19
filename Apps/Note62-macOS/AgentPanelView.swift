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
        UserDefaults.standard.set(SettingsSection.agent.rawValue, forKey: SettingsSection.storageKey)
        openSettings()
    }

    var body: some View {
        VStack(spacing: 0) {
            AgentHeader(model: model, session: session) { openAgentSettings() }
            chrome.hairline.frame(height: 1)
            AgentRulesStrip(session: session)
            AgentWizardOfferStrip(session: session)
            AgentUpdateCard(model: model)
            if model.entries.isEmpty {
                AgentEmptyState(model: model) { openAgentSettings() }
            } else {
                AgentTranscript(model: model, session: session) { openAgentSettings() }
            }
            AgentRemoteStatusStrip(model: model) { openAgentSettings() }
            if model.awaitsRecipient { AgentContinueBar(model: model) }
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

// MARK: - Empty state

private struct AgentEmptyState: View {
    let model: AgentPanelModel
    let openSettings: () -> Void
    @Environment(\.chrome) private var chrome

    var body: some View {
        VStack(spacing: 10) {
            Spacer()
            AppIconView(.agent, size: 28.5).foregroundStyle(chrome.accent)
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
        case .askOpenNote: String(localized: "Ask about the open note or the text you selected.")
        }
    }

    /// The promise of approval holds for the direct API; a local ACP agent works with full rights.
    private var writeNote: String {
        switch model.emptyNote {
        case .ownTools:
            String(
                localized:
                    "This agent works with full rights: it reads and changes the files of your vault by itself, without asking."
            )
        case .writesDirectly:
            String(
                localized:
                    "The agent changes your notes by itself, without asking. You see each change in the conversation."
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

/// One row of the transcript: a message of the user, or one line of what the agent did in answer to it. The rows are
/// the unit of the lazy list, so a long turn (thousands of steps) draws only the rows that are on the screen.
private enum Row: Identifiable {
    case user(AgentChatEntry)
    case agent(AgentStepLine, showsAvatar: Bool)

    var id: Int {
        switch self {
        case .user(let entry): entry.id
        case .agent(let line, _): line.id
        }
    }

    @MainActor static func rows(_ entries: [AgentChatEntry], model: AgentPanelModel) -> [Row] {
        var rows: [Row] = []
        var run: [AgentChatEntry] = []
        func flush() {
            for (index, line) in model.stepLines(run).enumerated() {
                rows.append(.agent(line, showsAvatar: index == 0))
            }
            run = []
        }
        for entry in entries {
            if case .user = entry.kind {
                flush()
                rows.append(.user(entry))
            } else {
                run.append(entry)
            }
        }
        flush()
        return rows
    }
}

/// How far the view is from the end of the transcript, and how tall the transcript is.
private struct ScrollMetrics: Equatable {
    var gapToEnd: CGFloat
    var contentHeight: CGFloat
}

private struct AgentTranscript: View {
    let model: AgentPanelModel
    let session: VaultSession
    let openSettings: () -> Void
    @Environment(\.chrome) private var chrome
    /// The view follows the end of the answer only while the person is at the end (scrolling up stops it).
    @State private var followsEnd = true

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(Row.rows(model.entries, model: model)) { row in
                        switch row {
                        case .user(let entry):
                            UserMessage(entry: entry).padding(.top, 4)
                        case .agent(let line, let showsAvatar):
                            AgentLine(
                                line: line, showsAvatar: showsAvatar, model: model, session: session,
                                openSettings: openSettings)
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
            .onScrollGeometryChange(for: ScrollMetrics.self) { geometry in
                ScrollMetrics(
                    gapToEnd: geometry.contentSize.height - geometry.contentOffset.y - geometry.containerSize.height,
                    contentHeight: geometry.contentSize.height)
            } action: { old, new in
                // A change of the height is the transcript growing (it is followed below), not the person scrolling.
                if old.contentHeight == new.contentHeight { followsEnd = new.gapToEnd < 40 }
            }
            // Only the count and the last entry are compared, not the whole transcript (thousands of entries).
            .onChange(of: model.entries.count) { if followsEnd { proxy.scrollTo("bottom") } }
            .onChange(of: model.entries.last) { if followsEnd { proxy.scrollTo("bottom") } }
            .onChange(of: model.isRunning) {
                followsEnd = true
                proxy.scrollTo("bottom")
            }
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
                    .foregroundStyle(chrome.parts.agentUserText)
                    .textSelection(.enabled)
                    .padding(.horizontal, 13)
                    .padding(.vertical, 10)
                    .background(
                        chrome.parts.agentUserBackground,
                        in: UnevenRoundedRectangle(
                            topLeadingRadius: 14, bottomLeadingRadius: 14, bottomTrailingRadius: 4,
                            topTrailingRadius: 14)
                    )
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.leading, 40)
                SentAttachmentsLine(attachments: entry.attachments, isAvailable: entry.isAttachmentAvailable)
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

private struct AgentLine: View {
    let line: AgentStepLine
    let showsAvatar: Bool
    let model: AgentPanelModel
    let session: VaultSession
    let openSettings: () -> Void
    @Environment(\.chrome) private var chrome

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Circle().fill(chrome.accentSoft).frame(width: 24, height: 24)
                .overlay(Circle().fill(chrome.accent).frame(width: 10, height: 10))
                .accessibilityHidden(true)
                .opacity(showsAvatar ? 1 : 0)
            Group {
                switch line {
                case .steps(let row):
                    AgentStepRowView(row: row)
                case .entry(let entry):
                    EntryView(entry: entry, model: model, session: session, openSettings: openSettings)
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
        case .agentNote(let text):
            Text(text).chromeFont(11).foregroundStyle(chrome.muted).textSelection(.enabled)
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
        case .externalChanges(let paths, let rescan):
            AgentExternalChangesCard(paths: paths, rescan: rescan, session: session)
        case .remoteConflicts(let conflicts):
            AgentRemoteConflictsCard(conflicts: conflicts, session: session)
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
            String(localized: "The permission level changed, so a new conversation started.")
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
        }
    }
}

private struct FailureView: View {
    let failure: AgentFailure
    let openSettings: () -> Void
    /// Sends the last message again; `nil` when the failure does not offer it.
    let retry: (() -> Void)?
    @Environment(\.chrome) private var frameChrome

    /// The card draws its own background: it has the general palette, not the one of the part it lies in.
    private var chrome: ChromePalette { frameChrome.onSurface(.diffRemovedBG) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label {
                Text(message).chromeFont(11.5).foregroundStyle(chrome.dangerText)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } icon: {
                AppIconView(.alert).foregroundStyle(chrome.danger)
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
        // The surface draws its color itself (over the page), so that the text is worked out for what is drawn.
        .pageSurface(in: RoundedRectangle(cornerRadius: 10), surface: .diffRemovedBG)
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
        case .attachment(let reason): reason
        case .other(let detail): detail
        }
    }
}

// MARK: - Composer

private struct AgentComposer: View {
    @Bindable var model: AgentPanelModel
    @Environment(\.chrome) private var frameChrome

    /// The field draws its own background (`agent.composerBg`): the general palette, not the one of the panel.
    private var chrome: ChromePalette { frameChrome.onSurface(.agentComposerBG) }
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
            if !model.imageAttachments.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(model.imageAttachments) { image in
                            ImageAttachmentChip(image: image) { model.removeImage(image.id) }
                        }
                    }
                }
            }
            if !model.fileAttachments.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(model.fileAttachments) { file in
                            FileAttachmentChip(file: file) { model.removeFile(file.id) }
                        }
                    }
                }
            }
            if let notice = model.imageNotice {
                Text(notice).chromeFont(10.5).foregroundStyle(chrome.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
            TextField("Ask the agent…", text: $model.draft, axis: .vertical)
                .textFieldStyle(.plain)
                .chromeFont(12.5)
                .lineLimit(2...6)
                .focused($focused)
                .onSubmit { model.send() }
                // Any type: a clipboard of a screenshot tool may name its file in a form the narrower list misses.
                .onPasteCommand(of: [.item]) { _ in pasteFromClipboard(into: model) }
                .dropDestination(for: URL.self) { urls, _ in dropFiles(urls, into: model) }
                .accessibilityLabel(Text("Message to the agent"))
            // The row under the field: what the conversation costs on the left, the model and Send on the right.
            HStack(spacing: 8) {
                Button {
                    chooseFilesToAttach(for: model)
                } label: {
                    AppIconView(.attachment, size: 13)
                }
                .buttonStyle(.plain)
                .foregroundStyle(chrome.muted)
                .disabled(model.isRunning)
                .help(Text("Attach a file…"))
                .accessibilityLabel(Text("Attach a file…"))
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
                        Label("Stop", icon: .stop)
                    } else {
                        Label("Send", icon: .arrowUp)
                    }
                }
                .buttonStyle(AppButtonStyle(model.isRunning ? .secondary : .primary, palette: chrome))
                .disabled(!model.isRunning && !model.canSend)
                .help(model.isRunning ? Text("Stop") : Text("Send"))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .pageSurface(in: RoundedRectangle(cornerRadius: 14), surface: .agentComposerBG)
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(chrome.parts.agentComposerBorder))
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
                AppIconView(.close, size: 9)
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
