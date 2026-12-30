import AgentKit
import SharedUI
import SwiftUI
import ThemeKit

// The cards of a conversation with an ACP agent (docs/08, docs/09): the plan and the tool calls, and what a remote agent
// changed. The logic is in `AgentPanelModel`.

/// A card with the border and the background of the proposal cards.
private struct CardBackground: ViewModifier {
    @Environment(\.chrome) private var chrome

    func body(content: Content) -> some View {
        content
            .pageSurface(in: Rectangle())
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(chrome.border))
    }
}

// MARK: - Plan

struct AgentPlanCard: View {
    let items: [AgentPlanItem]
    @Environment(\.chrome) private var frameChrome

    /// The card draws its own background: it has the general palette, not the one of the part it lies in.
    private var chrome: ChromePalette { frameChrome.scoped(to: .page) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Plan").chromeFont(11, .semibold).foregroundStyle(chrome.muted)
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    AppIconView(symbol(item.status), size: 12)
                        .foregroundStyle(item.status == .completed ? chrome.success : chrome.accent)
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

    private func symbol(_ status: AgentPlanItem.Status) -> AppIcon {
        switch status {
        case .completed: .checkCircle
        case .inProgress: .inProgress
        case .pending: .circle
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
    var symbol: AppIcon {
        switch self {
        case .readNote: .note
        case .listFolder: .folder
        case .searchNotes: .search
        case .listTasks: .tasks
        case .listTags: .tag
        case .backlinks: .link
        case .listHabits, .readHabit, .logHabit, .unlogHabit: .checkCircle
        case .proposeEdit, .editNote: .edit
        case .createNote: .noteAdd
        case .deleteNote: .trash
        case .moveNote: .moveNote
        case .runCommand: .terminal
        case .fetch: .globe
        case .think: .brain
        case .other: .tools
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
            AppIconView(row.action.symbol, size: 11.5)
                .foregroundStyle(chrome.muted)
                .frame(width: 14)
                .accessibilityHidden(true)
            Text(row.title)
                .chromeFont(11).foregroundStyle(row.state == .failed ? chrome.dangerText : chrome.muted)
                .lineLimit(1).truncationMode(.middle)
            status
            if row.hasDetail {
                AppIconView(isExpanded ? .chevronDown : .chevronRight, size: 9).foregroundStyle(chrome.muted)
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
            AppIconView(.check, size: 9.5)
                .foregroundStyle(chrome.success).accessibilityHidden(true)
        case .failed:
            AppIconView(.alert, size: 10.5)
                .foregroundStyle(chrome.danger).accessibilityHidden(true)
        case .interrupted:
            AppIconView(.minusCircle, size: 10.5)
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
                    if let error = item.errorText {
                        Text(error).chromeFont(10).foregroundStyle(chrome.dangerText).lineLimit(6)
                            .textSelection(.enabled)
                    }
                    if let note = item.noteText {
                        Text(note).chromeFont(10).foregroundStyle(chrome.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.leading, 20)
        .padding(.vertical, 2)
    }
}

// MARK: - Changes of a remote agent

/// Files that changed in the vault during the turn of a remote agent, and that Note62 did not see as proposals: the
/// panel lists them (docs/08, "Vzdálený agent v panelu").
struct AgentExternalChangesCard: View {
    let paths: [String]
    let rescan: Bool
    let session: VaultSession
    @Environment(\.chrome) private var frameChrome

    /// A card tinted with the "removed" color over the panel: the colors are worked out for that composed color.
    private var chrome: ChromePalette { frameChrome.onTint(.removed) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Changed without your approval", icon: .alert)
                .chromeFont(11.5, .semibold).foregroundStyle(chrome.dangerText)
            Text(
                "The agent changed these files with its own tools, not through Note62. Check them in the notes."
            )
            .chromeFont(11).foregroundStyle(chrome.muted).fixedSize(horizontal: false, vertical: true)
            ForEach(paths, id: \.self) { path in
                HStack(spacing: 8) {
                    AppIconView(
                        isNote(path) ? session.noteIcon(.note, atPath: path) : session.folderIcon(atPath: path),
                        size: 12
                    )
                    .foregroundStyle(chrome.muted).accessibilityHidden(true)
                    Text(path).chromeFont(11).foregroundStyle(chrome.text).lineLimit(2).truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if isNote(path) {
                        Button("Open") { session.open(path) }
                            .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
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
        .tintedSurface(in: Rectangle(), .removed)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(chrome.border))
        .accessibilityElement(children: .contain)
    }

    private func isNote(_ path: String) -> Bool { path.lowercased().hasSuffix(".md") }
}

// MARK: - Writes of a remote agent that the vault did not take

/// The server told the panel that a write of the remote agent did not go into the vault, because the vault changed
/// meanwhile (docs/08, "Vzdálený agent v panelu"). Nothing was overwritten.
struct AgentRemoteConflictsCard: View {
    let conflicts: [AgentRemoteConflict]
    let session: VaultSession
    @Environment(\.chrome) private var frameChrome

    /// A card tinted with the "removed" color over the panel: the colors are worked out for that composed color.
    private var chrome: ChromePalette { frameChrome.onTint(.removed) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Not applied: the note changed meanwhile", icon: .alert)
                .chromeFont(11.5, .semibold).foregroundStyle(chrome.dangerText)
            Text(
                """
                The agent's change was not written because the note in the vault changed in the meantime. \
                Nothing was overwritten.
                """
            )
            .chromeFont(11).foregroundStyle(chrome.muted).fixedSize(horizontal: false, vertical: true)
            ForEach(conflicts, id: \.path) { conflict in
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        AppIconView(session.noteIcon(.note, atPath: conflict.path), size: 12)
                            .foregroundStyle(chrome.muted).accessibilityHidden(true)
                        Text(conflict.path).chromeFont(11).foregroundStyle(chrome.text).lineLimit(2)
                            .truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading)
                        Button("Open") { session.open(conflict.path) }
                            .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
                    }
                    if let copy = conflict.copy {
                        Text("Agent's version, saved when the session ends: \(copy)")
                            .chromeFont(11).foregroundStyle(chrome.muted).lineLimit(3).truncationMode(.middle)
                    } else if conflict.deleted {
                        Text("The agent wanted to delete this note. It was not deleted.")
                            .chromeFont(11).foregroundStyle(chrome.muted)
                    } else {
                        Text("The note keeps the vault's version.")
                            .chromeFont(11).foregroundStyle(chrome.muted)
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .tintedSurface(in: Rectangle(), .removed)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(chrome.border))
        .accessibilityElement(children: .contain)
    }
}
