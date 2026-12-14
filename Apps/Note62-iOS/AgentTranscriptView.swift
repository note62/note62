import AgentKit
import IntelligenceKit
import SharedUI
import SwiftUI

enum AgentNames {
    /// The name of a note without folders and `.md`.
    static func title(of path: String) -> String {
        let name = (path as NSString).lastPathComponent
        return name.lowercased().hasSuffix(".md") ? String(name.dropLast(3)) : name
    }
}

/// A user message, or the run of entries the agent produced in answer to it.
private enum AgentBlock: Identifiable {
    case user(AgentChatEntry)
    case agent(id: Int, [AgentChatEntry])

    var id: Int {
        switch self {
        case .user(let entry): entry.id
        case .agent(let id, _): id
        }
    }

    static func blocks(_ entries: [AgentChatEntry]) -> [AgentBlock] {
        var blocks: [AgentBlock] = []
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

struct AgentTranscriptView: View {
    let model: AgentPanelModel

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    ForEach(AgentBlock.blocks(model.entries)) { block in
                        switch block {
                        case .user(let entry): AgentUserMessage(entry: entry)
                        case .agent(_, let entries): AgentRunView(entries: entries, model: model)
                        }
                    }
                    if model.isRunning {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text("Working…").font(.footnote).foregroundStyle(.secondary)
                        }
                        .accessibilityElement(children: .combine)
                    }
                    Color.clear.frame(height: 1).id("bottom")
                }
                .padding(16)
            }
            .onChange(of: model.entries) { proxy.scrollTo("bottom") }
            .onChange(of: model.isRunning) { proxy.scrollTo("bottom") }
            .defaultScrollAnchor(.bottom)
            .scrollDismissesKeyboard(.interactively)
        }
    }
}

private struct AgentUserMessage: View {
    let entry: AgentChatEntry

    var body: some View {
        if case .user(let text, let note, let selection) = entry.kind {
            VStack(alignment: .trailing, spacing: 4) {
                Text(text)
                    .padding(.horizontal, 13)
                    .padding(.vertical, 9)
                    .foregroundStyle(.white)
                    .background(.tint, in: RoundedRectangle(cornerRadius: 16))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.leading, 40)
                if let note {
                    Text(Self.context(note: note, selection: selection))
                        .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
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

private struct AgentRunView: View {
    let entries: [AgentChatEntry]
    let model: AgentPanelModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(model.stepLines(entries)) { item in
                switch item {
                case .steps(let row): AgentStepLineView(row: row)
                case .entry(let entry): AgentEntryView(entry: entry, model: model)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct AgentStepLineView: View {
    let row: AgentStepRow

    var body: some View {
        HStack(spacing: 6) {
            switch row.state {
            case .running: ProgressView().controlSize(.mini)
            case .done: Image(systemName: "checkmark").foregroundStyle(.secondary)
            case .failed, .interrupted: Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
            }
            Text(row.title).lineLimit(1).truncationMode(.middle)
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .combine)
    }
}

private struct AgentEntryView: View {
    let entry: AgentChatEntry
    let model: AgentPanelModel

    var body: some View {
        switch entry.kind {
        case .user, .tool, .toolCall, .plan, .permission:
            // The tool calls are lines (`AgentStepLineView`); plans and permission cards only exist for ACP agents,
            // which run on a Mac (their requests are answered there).
            EmptyView()
        case .externalChanges(let paths, let rescan):
            AgentExternalChangesView(paths: paths, rescan: rescan)
        case .remoteConflicts(let conflicts):
            AgentRemoteConflictsView(conflicts: conflicts)
        case .fileChange(let change):
            AgentFileChangeView(change: change)
        case .assistant(let text):
            Text(Self.markdown(text)).lineSpacing(3).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        case .agentNote(let text):
            Text(text).font(.footnote).foregroundStyle(.secondary).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        case .proposal(let proposal, let problem, let isBusy):
            AgentProposalCard(proposal: proposal, problem: problem, isBusy: isBusy, model: model)
        case .skipped(let path):
            Text("“\(AgentNames.title(of: path))” was left out: it is locked, excluded or missing.")
                .font(.footnote).foregroundStyle(.secondary)
        case .failure(let failure):
            Label(AgentTexts.message(of: failure), systemImage: "exclamationmark.triangle.fill")
                .font(.footnote).foregroundStyle(.red)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.red.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
        case .notice(let notice):
            Text(AgentTexts.text(of: notice)).font(.footnote).foregroundStyle(.secondary)
        }
    }

    /// Inline Markdown (bold, code, links) with the line breaks of the answer.
    private static func markdown(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }
}

/// The words of the failures and notices of a conversation.
enum AgentTexts {
    static func message(of failure: AgentFailure) -> String {
        switch failure {
        case .missingAPIKey: String(localized: "There is no API key. Add one in the settings.")
        case .network(let detail): String(localized: "The connection failed: \(detail)")
        case .api(let status, let detail): String(localized: "The API answered with an error (\(status)): \(detail)")
        case .contextTooLarge:
            String(localized: "The conversation is too long. Start a new one or attach less.")
        case .toolRoundLimit(let rounds):
            String(localized: "The agent used more than \(rounds) rounds of tools and was stopped.")
        case .acpSandboxed, .acpAgentMissing, .acpLaunch, .acpDisconnected, .quickAction, .onDevice:
            String(localized: "This agent is not available on this device.")
        case .remoteLink(let issue): RemoteAgentText.issue(issue)
        case .noteNotAvailable: String(localized: "This note is locked or excluded from the agent.")
        case .other(let detail): detail
        }
    }

    /// Why the model of the device cannot be used.
    static func reason(_ reason: OnDeviceUnavailableReason) -> String {
        switch reason {
        case .systemTooOld: String(localized: "AI on this device needs iOS 26 or later.")
        case .frameworkMissing:
            String(localized: "This build of Note62 was made without support for AI on this device.")
        case .deviceNotEligible: String(localized: "This device does not support Apple Intelligence.")
        case .appleIntelligenceNotEnabled:
            String(localized: "Apple Intelligence is turned off. Turn it on in Settings.")
        case .modelNotReady:
            String(localized: "The Apple Intelligence model is still downloading. Try again in a while.")
        case .unknown: String(localized: "AI on this device is not available.")
        }
    }

    static func text(of notice: AgentNotice) -> String {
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
        case .freshAgentContext:
            String(
                localized: """
                    The agent gets nothing from this conversation: it starts with a new context, because the earlier \
                    messages may quote a note that is protected now.
                    """)
        case .recipientGone(let name):
            String(
                localized: """
                    This conversation was held with \(name), which is no longer in the settings. It is shown for \
                    reading. Choose an agent to continue: only then does it get the earlier messages.
                    """)
        case .turnLimit, .conversationDeleted, .onDeviceFallback:
            String(localized: "A new conversation started.")
        case .agentChangesUnknown:
            AgentSafetyNoticeText.text(of: notice)
        }
    }
}
