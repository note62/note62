import AgentKit
import SharedUI
import SwiftUI

// The cards of a conversation with an ACP agent (docs/08, docs/09): the plan, the tool calls, the permission
// questions and the files the agent changed with its own tools. The logic is in `AgentPanelModel`.

/// A card with the border and the background of the proposal cards.
private struct CardBackground: ViewModifier {
    @Environment(\.chrome) private var chrome

    func body(content: Content) -> some View {
        content
            .background(chrome.background)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(chrome.border))
    }
}

// MARK: - Plan

struct AgentPlanCard: View {
    let items: [AgentPlanItem]
    @Environment(\.chrome) private var chrome

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Plan").chromeFont(11, .semibold).foregroundStyle(chrome.muted)
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: symbol(item.status))
                        .font(.system(size: 11))
                        .foregroundStyle(item.status == .completed ? chrome.addedText : chrome.accent)
                        .accessibilityHidden(true)
                    Text(item.content).chromeFont(11.5)
                        .foregroundStyle(item.status == .completed ? chrome.muted : chrome.text)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .accessibilityElement(children: .combine)
                .accessibilityValue(Text(spoken(item.status)))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(CardBackground())
    }

    private func symbol(_ status: AgentPlanItem.Status) -> String {
        switch status {
        case .completed: "checkmark.circle.fill"
        case .inProgress: "circle.lefthalf.filled"
        case .pending: "circle"
        }
    }

    private func spoken(_ status: AgentPlanItem.Status) -> String {
        switch status {
        case .completed: String(localized: "Done")
        case .inProgress: String(localized: "In progress")
        case .pending: String(localized: "Waiting")
        }
    }
}

// MARK: - Steps

private extension AgentStep.Action {
    var symbol: String {
        switch self {
        case .readNote: "doc.text"
        case .listFolder: "folder"
        case .searchNotes: "magnifyingglass"
        case .listTasks: "checklist"
        case .listTags: "tag"
        case .backlinks: "link"
        case .proposeEdit, .editNote: "pencil"
        case .createNote: "doc.badge.plus"
        case .deleteNote: "trash"
        case .moveNote: "arrow.right.doc.on.clipboard"
        case .runCommand: "terminal"
        case .fetch: "globe"
        case .think: "brain"
        case .other: "wrench.and.screwdriver"
        }
    }
}

/// One step of the agent as a line: what it does, in words, with the state; the command, the arguments and the
/// start of the result are behind a click on the line (docs/08, docs/09).
struct AgentStepRowView: View {
    let row: AgentStepRow
    #if DEBUG
    // `-N62AgentStepsOpen YES` for screenshots (no clicking in the app).
    @State private var isExpanded = UserDefaults.standard.bool(forKey: "N62AgentStepsOpen")
    #else
    @State private var isExpanded = false
    #endif
    @Environment(\.chrome) private var chrome

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if row.hasDetail {
                Button {
                    isExpanded.toggle()
                } label: {
                    line
                }
                .buttonStyle(.plain)
                .accessibilityHint(Text(isExpanded ? "Hides the detail" : "Shows the detail"))
            } else {
                line
            }
            if isExpanded { detail }
        }
        .accessibilityElement(children: .contain)
    }

    private var line: some View {
        HStack(spacing: 6) {
            Image(systemName: row.action.symbol)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(chrome.muted)
                .frame(width: 14)
                .accessibilityHidden(true)
            Text(row.title)
                .chromeFont(11).foregroundStyle(row.state == .failed ? chrome.dangerText : chrome.muted)
                .lineLimit(1).truncationMode(.middle)
            status
            if row.hasDetail {
                Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                    .font(.system(size: 8, weight: .semibold)).foregroundStyle(chrome.muted)
                    .accessibilityHidden(true)
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(row.title))
        .accessibilityValue(Text(spoken))
    }

    @ViewBuilder private var status: some View {
        switch row.state {
        case .running:
            ProgressView().controlSize(.mini).scaleEffect(0.7).frame(width: 12, height: 12)
                .accessibilityHidden(true)
        case .done:
            Image(systemName: "checkmark").font(.system(size: 8.5, weight: .bold))
                .foregroundStyle(chrome.addedText).accessibilityHidden(true)
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 9.5))
                .foregroundStyle(chrome.danger).accessibilityHidden(true)
        case .interrupted:
            Image(systemName: "minus.circle").font(.system(size: 9.5))
                .foregroundStyle(chrome.muted).accessibilityHidden(true)
        }
    }

    /// The state for VoiceOver: the state of the line, how many calls of a merged line did not succeed, and whether
    /// the detail is open.
    private var spoken: String {
        var parts: [String] = []
        switch row.state {
        case .running: parts.append(String(localized: "In progress"))
        case .done: parts.append(String(localized: "Done"))
        case .failed: parts.append(String(localized: "Failed"))
        case .interrupted: parts.append(String(localized: "Interrupted"))
        }
        if row.items.count > 1, row.failedCount > 0 {
            parts.append(String(localized: "\(row.failedCount) did not succeed"))
        }
        if row.hasDetail { parts.append(isExpanded ? String(localized: "Expanded") : String(localized: "Collapsed")) }
        return parts.joined(separator: ", ")
    }

    private var detail: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(row.items) { item in
                VStack(alignment: .leading, spacing: 2) {
                    if row.items.count > 1 {
                        Text(item.title).chromeFont(10.5, .medium).foregroundStyle(chrome.text)
                    }
                    ForEach(Array(item.objects.enumerated()), id: \.offset) { _, object in
                        Text(object).chromeFont(10.5).foregroundStyle(chrome.muted)
                    }
                    if let input = item.input {
                        Text(input).font(.system(size: 10, design: .monospaced)).foregroundStyle(chrome.text)
                            .lineLimit(4).textSelection(.enabled)
                    }
                    if let output = item.output {
                        Text(output).chromeFont(10).foregroundStyle(chrome.muted).lineLimit(5)
                            .textSelection(.enabled)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.leading, 20)
        .padding(.vertical, 2)
    }
}

// MARK: - Permission

struct AgentPermissionCardView: View {
    let card: AgentPermissionCard
    let model: AgentPanelModel
    @Environment(\.chrome) private var chrome

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "hand.raised.fill").font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(chrome.accent).accessibilityHidden(true)
                Text("The agent asks for permission").chromeFont(11.5, .semibold).foregroundStyle(chrome.text)
            }
            if !card.title.isEmpty {
                Text(card.title).chromeFont(11.5).foregroundStyle(chrome.text)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let detail = card.detail, detail != card.title {
                // The whole of it, as the agent wrote it: the person decides on what will run, not on a part of it.
                ScrollView(.vertical) {
                    Text(detail).font(.system(size: 11, design: .monospaced)).foregroundStyle(chrome.text)
                        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(6)
                }
                .frame(maxHeight: 160)
                .background(chrome.background, in: RoundedRectangle(cornerRadius: 6))
            }
            switch card.state {
            case .pending:
                VStack(spacing: 6) {
                    ForEach(card.options) { option in
                        Button {
                            model.answerPermission(card.id, option: option.id)
                        } label: {
                            Text(option.name).chromeFont(11.5, .semibold).frame(maxWidth: .infinity, minHeight: 30)
                        }
                        .buttonStyle(AgentChoiceButtonStyle(prominent: option.allows))
                    }
                }
            case .chosen(let id):
                let option = card.options.first { $0.id == id }
                Label(
                    String(localized: "Your answer: \(option?.name ?? id)"),
                    systemImage: option?.allows == true ? "checkmark.circle.fill" : "xmark.circle"
                )
                .chromeFont(11.5, .medium)
                .foregroundStyle(option?.allows == true ? chrome.addedText : chrome.muted)
            case .cancelled:
                Label("Not answered", systemImage: "minus.circle").chromeFont(11.5, .medium)
                    .foregroundStyle(chrome.muted)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(CardBackground())
        .accessibilityElement(children: .contain)
    }
}

private struct AgentChoiceButtonStyle: ButtonStyle {
    let prominent: Bool
    @Environment(\.chrome) private var chrome
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(prominent ? Color.white : chrome.text)
            .background(prominent ? chrome.accent : chrome.background, in: RoundedRectangle(cornerRadius: 8))
            .overlay {
                if !prominent { RoundedRectangle(cornerRadius: 8).strokeBorder(chrome.border) }
            }
            .opacity(isEnabled ? (configuration.isPressed ? 0.8 : 1) : 0.5)
            .contentShape(RoundedRectangle(cornerRadius: 8))
    }
}

// MARK: - Changes outside ACP

/// Files the agent changed with its own tools, outside ACP: Note62 did not see them as proposals, so the panel
/// lists them (docs/08, "Riziko").
struct AgentExternalChangesCard: View {
    let paths: [String]
    let rescan: Bool
    let session: VaultSession
    @Environment(\.chrome) private var chrome

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Changed without your approval", systemImage: "exclamationmark.triangle.fill")
                .chromeFont(11.5, .semibold).foregroundStyle(chrome.dangerText)
            Text(
                "The agent changed these files with its own tools, not through Note62. Check them in the notes."
            )
            .chromeFont(11).foregroundStyle(chrome.muted).fixedSize(horizontal: false, vertical: true)
            ForEach(paths, id: \.self) { path in
                HStack(spacing: 8) {
                    Image(systemName: isNote(path) ? "doc.text" : "folder").font(.system(size: 11))
                        .foregroundStyle(chrome.muted).accessibilityHidden(true)
                    Text(path).chromeFont(11).foregroundStyle(chrome.text).lineLimit(2).truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if isNote(path) {
                        Button("Open") { session.open(path) }.controlSize(.small)
                    }
                }
            }
            if rescan {
                Text("The list may be incomplete: more files could have changed.")
                    .chromeFont(11).foregroundStyle(chrome.muted)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(chrome.removedBackground.opacity(0.5))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(chrome.border))
        .accessibilityElement(children: .contain)
    }

    private func isNote(_ path: String) -> Bool { path.lowercased().hasSuffix(".md") }
}

// MARK: - Notes changed by the agent's own tools

/// A note the agent changed with its own tools: the diff against the text before the turn, and the way back.
struct AgentFileChangeCard: View {
    let change: AgentFileChange
    let model: AgentPanelModel
    let session: VaultSession
    @Environment(\.chrome) private var chrome

    var body: some View {
        VStack(spacing: 0) {
            header
            if change.isRevertible {
                chrome.hairline.opacity(0.6).frame(height: 1)
                DiffView(diff: change.diff)
            }
            footer
        }
        .modifier(CardBackground())
        .accessibilityElement(children: .contain)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(title, systemImage: "exclamationmark.triangle.fill")
                .chromeFont(11.5, .semibold).foregroundStyle(chrome.dangerText)
            Text(change.path).chromeFont(11).foregroundStyle(chrome.text).lineLimit(2).truncationMode(.middle)
            if !change.isRevertible {
                Text(unknownReason)
                    .chromeFont(11).foregroundStyle(chrome.muted).fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private var unknownReason: LocalizedStringKey {
        switch change.reason {
        case .notText?:
            "The note is not UTF-8 text, so it cannot be compared. Check the note yourself: nothing can be undone here."
        case .limit?: "Too many notes to compare in detail. Check the note yourself: nothing can be undone here."
        case .incompleteSnapshot?:
            // swiftlint:disable:next line_length
            "The notes could not be read completely before the turn, so it is not known whether this note is new. Check the note yourself: nothing can be undone here."
        case .editedByYou?:
            // swiftlint:disable:next line_length
            "You saved this note from the editor during the turn as well, so the agent’s part cannot be told apart. Check the note yourself: nothing can be undone here."
        case .tooLarge?, nil: "Too large to compare. Check the note yourself: nothing can be undone here."
        }
    }

    private var title: LocalizedStringKey {
        switch change.kind {
        case .created: "Created without your approval"
        case .deleted: "Deleted without your approval"
        case .modified, .changed: "Changed without your approval"
        }
    }

    @ViewBuilder
    private var footer: some View {
        if change.isRevertible {
            VStack(alignment: .leading, spacing: 8) {
                switch change.state {
                case .pending:
                    HStack(spacing: 8) {
                        Button {
                            Task { await model.undoChange(path: change.path) }
                        } label: {
                            Text("Undo the Change").chromeFont(11.5, .semibold).frame(
                                maxWidth: .infinity, minHeight: 30)
                        }
                        .buttonStyle(AgentChoiceButtonStyle(prominent: true))
                        if change.kind != .deleted {
                            Button {
                                session.open(change.path)
                            } label: {
                                Text("Open Note").chromeFont(11.5, .semibold).frame(
                                    maxWidth: .infinity, minHeight: 30)
                            }
                            .buttonStyle(AgentChoiceButtonStyle(prominent: false))
                        }
                    }
                case .undone:
                    Label("Change undone", systemImage: "arrow.uturn.backward.circle.fill")
                        .chromeFont(11.5, .medium).foregroundStyle(chrome.addedText)
                case .conflict:
                    Label(
                        "The note changed again since. Nothing was undone.",
                        systemImage: "exclamationmark.triangle.fill"
                    )
                    .chromeFont(11.5, .medium).foregroundStyle(chrome.dangerText)
                case .expired:
                    Label(
                        "A newer turn replaced this one: the undo is not available here any more.",
                        systemImage: "clock.arrow.circlepath"
                    )
                    .chromeFont(11.5, .medium).foregroundStyle(chrome.muted)
                case .failed:
                    Label("The change could not be undone.", systemImage: "exclamationmark.triangle.fill")
                        .chromeFont(11.5, .medium).foregroundStyle(chrome.dangerText)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .top) { chrome.hairline.opacity(0.6).frame(height: 1) }
        }
    }
}

// MARK: - Choosing the agent

/// The agent of the conversation, chosen in the header: the direct APIs that are set up and the ACP agents that are
/// on and found on this Mac. Without any, the menu has only the way to the settings.
struct AgentPicker: View {
    let model: AgentPanelModel
    let openSettings: () -> Void
    @Environment(\.chrome) private var chrome
    @State private var searchPath: String?

    private var providers: [ProviderChoice] { model.providerChoices }
    private var agents: [AgentBackend] {
        model.acpChoices.filter { choice in
            guard case .acp(let id) = choice, let executable = model.acpExecutable(id) else { return false }
            // The launcher's policy: the login shell's PATH, or the PATH of the app with the usual directories.
            let path =
                searchPath
                ?? ([ProcessInfo.processInfo.environment["PATH"]].compactMap { $0 }
                + LoginShellPath.fallbackDirectories).joined(separator: ":")
            return LoginShellPath.resolve(executable, searchPath: path) != nil
        }
    }

    var body: some View {
        Menu {
            if !providers.isEmpty {
                Section("Direct API") {
                    ForEach(providers, id: \.self) { choice in
                        Button {
                            model.selectProvider(choice)
                        } label: {
                            if model.isSelected(choice) {
                                Label(ProviderTitle.text(choice), systemImage: "checkmark")
                            } else {
                                Text(ProviderTitle.text(choice))
                            }
                        }
                    }
                }
            }
            if !agents.isEmpty {
                Section("Agents") {
                    ForEach(agents, id: \.self) { choice in
                        Button {
                            model.selectBackend(choice)
                        } label: {
                            if choice == model.backend {
                                Label(title(choice), systemImage: "checkmark")
                            } else {
                                Text(title(choice))
                            }
                        }
                    }
                }
            }
            if !providers.isEmpty || !agents.isEmpty { Divider() }
            Button("Agent Settings…", action: openSettings)
        } label: {
            HStack(spacing: 7) {
                Circle().fill(chrome.accent).frame(width: 8, height: 8).accessibilityHidden(true)
                Text(model.currentAgentName).chromeFont(12, .semibold).foregroundStyle(chrome.text).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(chrome.muted).accessibilityHidden(true)
            }
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(chrome.background, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(chrome.border))
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel(Text("Agent \(model.currentAgentName)"))
        .help("Choose the Agent")
        .task { if !BuildFlavor.isSandboxed { searchPath = await LoginShellPath.read() } }
    }

    private func title(_ backend: AgentBackend) -> String {
        if case .acp(let id) = backend { return String(localized: "\(model.acpAgentTitle(id)) · ACP · local") }
        return model.currentAgentName
    }
}

/// The texts of the notices about an agent that writes with its own tools (docs/08, "Zápis mimo Note62").
enum AgentSafetyNoticeText {
    static func text(of notice: AgentNotice) -> String {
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
