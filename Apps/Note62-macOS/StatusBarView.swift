import EditorKit
import Foundation
import GitKit
import MarkdownKit
import SharedUI
import SwiftUI
import ThemeKit
import VaultKit

/// The status bar over the whole width of the window (docs/09), 26 pt: on the left the facts about the open note
/// (the format, the number of backlinks, of lines, of words and of characters and, while the editor is shown, the
/// line and column of the cursor), the state of saving and, while it works, of the indexing; on the right the state
/// of the agent and, last, the state of synchronization in words. The backlinks and the agent open their cards of
/// the right panel.
struct WindowStatusBar: View {
    static let height: CGFloat = 26

    let session: VaultSession
    let agent: AgentPanelModel?
    /// The cursor is in the editor: its position is shown only while the editor is.
    let mode: ViewMode
    /// The section of the left panel: the Tags section adds the statistics of the tags to the bar.
    let section: SidebarSection
    /// Shows the notes with a tag (the same as a click in the list of tags).
    let openTag: (String) -> Void
    /// Shows the right panel on this card (it is shown, if hidden).
    let showCard: (InspectorTab) -> Void
    @Environment(\.chrome) private var chrome
    @Environment(\.gitState) private var git
    @State private var counts = Counts()
    @State private var backlinks = 0

    /// The note whose facts the bar shows: not while a view, an attachment or the tasks cover it.
    private var note: OpenNote? {
        session.openAttachmentPath == nil && session.taskView == nil && session.openView == nil ? session.openNote : nil
    }

    /// The name of the format of the open file: the language of a diagram file, Markdown otherwise.
    static func format(of path: String) -> String {
        if CSVFile.isCSV(path) { return "CSV" }
        if let data = DataFile(fileName: path) { return data.formatName }
        return switch DiagramFile(fileName: path) {
        case .mermaid: "Mermaid"
        case .plantuml: "PlantUML"
        case nil: "Markdown"
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            if let note {
                Text(verbatim: Self.format(of: note.path))
                if showsBacklinks(of: note) {
                    StatusItemButton(
                        help: "Show the backlinks of the note", action: { showCard(.links) },
                        label: {
                            HStack(spacing: 3) {
                                AppIconView(.link, size: 11.5)
                                Text("\(backlinks) backlinks")
                            }
                        })
                }
                Text("\(counts.lines) lines")
                Text("\(counts.words) words")
                Text("\(counts.characters) characters")
                if mode != .preview {
                    // The editor does not report moves of the cursor, so the position is read a few times a second.
                    TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                        let position = Self.position(in: note.text, at: note.editor.selection.location)
                        Text("Ln \(position.line), Col \(position.column)")
                    }
                }
                SaveStatusView(status: note.status)
                if session.root.item(at: note.path)?.kind == .attachment {
                    AttachmentStatusItems(session: session, path: note.path, fileOnly: true, saveStatus: note.status)
                        .id(note.path)
                }
            }
            if let attachment = session.openAttachmentPath, session.taskView == nil, session.openView == nil {
                AttachmentStatusItems(session: session, path: attachment).id(attachment)
            }
            statistics
            IndexingStatus(session: session)
            Spacer(minLength: 0)
            if let git { GitStatusItem(model: git) }
            if let agent { AgentStatusButton(model: agent) { showCard(.agent) } }
            SyncPill(session: session)
        }
        .chromeFont(11.5)
        .foregroundStyle(chrome.muted)
        .monospacedDigit()
        .padding(.horizontal, 8)
        .frame(height: Self.height)
        .overlay(alignment: .top) { ThinDivider(palette: chrome) }
        .task(id: note?.text) {
            guard let text = note?.text else { return }
            // Typing does not count on every key: the numbers follow after a short pause, off the main thread.
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            counts = await Task.detached(priority: .utility) { Counts(text: text) }.value
        }
        .task(id: BacklinkKey(path: note?.path, revision: session.indexRevision, ready: session.index != nil)) {
            guard let path = note?.path, session.index != nil else {
                backlinks = 0
                return
            }
            let count = await session.backlinkCount(for: path)
            guard !Task.isCancelled else { return }
            backlinks = count
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Status Bar"))
    }

    /// The numbers of the open section (docs/09): of the tasks of the vault while a view of tasks is open, of the tags
    /// while the Tags section is, next to the facts of the open note; nothing for another view or an attachment.
    @ViewBuilder private var statistics: some View {
        if session.taskView != nil {
            TaskStatisticsItems(session: session)
        } else if let view = session.openView, session.openAttachmentPath == nil {
            ViewStatusItems(session: session, model: view)
        } else if section == .tags && session.openAttachmentPath == nil && session.openView == nil {
            if note != nil { ThinDivider(.vertical, palette: chrome).frame(height: 12) }
            TagStatisticsItems(session: session, openTag: openTag)
        }
    }

    /// Not for a locked note (the index leaves it out) and not before the index is ready for the first time.
    private func showsBacklinks(of note: OpenNote) -> Bool {
        session.index != nil && session.root.item(at: note.path)?.isLocked != true
    }

    private struct BacklinkKey: Hashable {
        let path: String?
        let revision: Int
        let ready: Bool
    }

    /// The numbers of the note that are counted off the main thread.
    struct Counts: Sendable, Equatable {
        var words = 0
        var characters = 0
        var lines = 0

        init() {}

        /// Counts what the user sees: the hidden stable ID of the note (docs/02) is left out.
        nonisolated init(text full: String) {
            let text = NoteIdentity.visibleText(full)
            words = WindowStatusBar.wordCount(text)
            characters = text.count
            lines = WindowStatusBar.lineCount(text)
        }
    }

    nonisolated static func wordCount(_ text: String) -> Int {
        text.split(whereSeparator: \.isWhitespace).count
    }

    /// The lines of the text: an empty text has none, and a newline at the end does not start another one.
    nonisolated static func lineCount(_ text: String) -> Int {
        guard !text.isEmpty else { return 0 }
        var count = 1
        for unit in text.utf8 where unit == UInt8(ascii: "\n") { count += 1 }
        return text.utf8.last == UInt8(ascii: "\n") ? count - 1 : count
    }

    /// The 1-based line and column of an offset (UTF-16 units, like the editor counts them).
    nonisolated static func position(in text: String, at offset: Int) -> (line: Int, column: Int) {
        let string = text as NSString
        let location = min(max(offset, 0), string.length)
        var line = 1
        var lineStart = 0
        var searchFrom = 0
        while searchFrom < location {
            let newline = string.range(
                of: "\n", options: [], range: NSRange(location: searchFrom, length: location - searchFrom))
            guard newline.location != NSNotFound else { break }
            line += 1
            lineStart = NSMaxRange(newline)
            searchFrom = lineStart
        }
        return (line, location - lineStart + 1)
    }
}

/// A fact of the status bar that can be clicked: the same muted text as the others, a hover tile under it.
struct StatusItemButton<Label: View>: View {
    let help: Text
    let action: () -> Void
    @ViewBuilder let label: () -> Label
    @Environment(\.chrome) private var chrome
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    init(help: LocalizedStringKey, action: @escaping () -> Void, @ViewBuilder label: @escaping () -> Label) {
        self.init(helpText: Text(help), action: action, label: label)
    }

    /// For a tooltip that is already a finished text (not a key of the catalog).
    init(helpText: Text, action: @escaping () -> Void, @ViewBuilder label: @escaping () -> Label) {
        help = helpText
        self.action = action
        self.label = label
    }

    var body: some View {
        Button(action: action) {
            label()
                .foregroundStyle(hovering && isEnabled ? chrome.text : chrome.parts.statusBarIcon)
                .opacity(isEnabled ? 1 : 0.5)
                .padding(.horizontal, 5)
                .frame(height: 20)
                .background(RoundedRectangle(cornerRadius: 5).fill(hovering && isEnabled ? chrome.hover : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
    }
}

/// The state of the agent as an icon with a tooltip; a click shows its card. Behind the icon is a short text with the
/// limits the active agent has reported (the fill of the context, the window of the subscription and when it
/// renews), with the details in the tooltip, and the icon that reads them again. An agent that reported nothing
/// shows nothing but the icon.
private struct AgentStatusButton: View {
    let model: AgentPanelModel
    let action: () -> Void

    var body: some View {
        // The text and the age in the tooltip move on with the time, also when nothing else changes.
        TimelineView(.periodic(from: .now, by: 30)) { context in
            let now = context.date
            let summary = model.quotaSummary(at: now)
            let activity = Self.help(model.activity)
            HStack(spacing: 0) {
                StatusItemButton(helpText: Self.tooltip(activity, summary, now, model), action: action) {
                    HStack(spacing: 6) {
                        AppIconView(Self.symbol(model.activity), size: 12.5).frame(width: 14)
                        if let text = summary.flatMap({ AgentQuotaText.compact($0, now: now) }) {
                            Text(verbatim: text)
                        }
                    }
                }
                .accessibilityLabel(Self.tooltip(activity, summary, now, model))
                if let summary {
                    StatusItemButton(
                        helpText: Text(
                            verbatim: AgentQuotaText.refreshHelp(summary, now: now, canRefresh: model.canRefreshQuota)),
                        action: { model.refreshQuota() },
                        label: { AppIconView(.refresh, size: 11.5).frame(width: 12) }
                    )
                    .disabled(!model.canRefreshQuota)
                }
            }
        }
    }

    private static func tooltip(
        _ activity: LocalizedStringKey, _ summary: AgentQuotaSummary?, _ now: Date, _ model: AgentPanelModel
    ) -> Text {
        guard let summary else { return Text(activity) }
        let detail = AgentQuotaText.detail(summary, now: now, canRefresh: model.canRefreshQuota)
        return Text(activity) + Text(verbatim: "\n" + detail)
    }

    private static func symbol(_ activity: AgentActivity) -> AppIcon {
        switch activity {
        case .idle: .agent
        case .running: .more
        case .waitingForApproval: .hand
        }
    }

    private static func help(_ activity: AgentActivity) -> LocalizedStringKey {
        switch activity {
        case .idle: "Agent: idle"
        case .running: "Agent: working"
        case .waitingForApproval: "Agent: waiting for your approval"
        }
    }
}

/// Saving state (the text "Saved" while everything is written).
struct SaveStatusView: View {
    let status: SaveStatus?
    @Environment(\.chrome) private var chrome

    var body: some View {
        switch status {
        case .unsaved, .saving:
            Text("Saving…")
        case .failed(let message):
            Label("Not saved", icon: .alert)
                .foregroundStyle(chrome.danger)
                .help(message)
        case .saved:
            Text("Saved")
        case .none:
            EmptyView()
        }
    }
}
