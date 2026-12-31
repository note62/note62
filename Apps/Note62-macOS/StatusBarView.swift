import EditorKit
import Foundation
import GitKit
import MarkdownKit
import SharedUI
import SwiftUI
import ThemeKit
import VaultKit

/// The status bar of the window (docs/09), 26 pt, in three parts that stand under the parts of
/// the window: the vault (synchronization, the index, Git) under the left panel, what is open under the middle and the
/// agent under the right panel; nothing under the ribbon. The part of a hidden panel moves into the middle. In a
/// narrow window whole items leave (`StatusBarItem`). The theme chooses the band behind them (`style.statusBar`,
/// `StatusBarBand`).
///
/// What the items read (`.task`) and the popovers belong to the bar, not to the items: `StatusBarRow` makes the items
/// once for every step.
struct WindowStatusBar: View {
    static let height: CGFloat = 26
    private static let space = "statusBar"

    let session: VaultSession
    let agent: AgentPanelModel?
    /// The cursor is in the editor: its position is shown only while the editor is.
    let mode: ViewMode
    /// The section of the left panel: the Tags section adds the statistics of the tags to the bar.
    let section: SidebarSection
    /// The widths of the panels beside the note; nil while a panel is hidden or only a layer over the note.
    let sidebarWidth: CGFloat?
    let inspectorWidth: CGFloat?
    /// Shows the notes with a tag (the same as a click in the list of tags).
    let openTag: (String) -> Void
    /// Shows the right panel on this card (it is shown, if hidden).
    let showCard: (InspectorTab) -> Void
    @Environment(\.chrome) private var chrome
    @Environment(\.gitState) private var git
    @AppStorage(RibbonLabels.storageKey) private var ribbonLabels = RibbonLabels.shownByDefault
    @State private var counts = Counts()
    @State private var backlinks = 0
    @State private var isSavingLong = false
    @State private var tags: TagStatistics?
    @State private var attachment = AttachmentStatus()
    @State private var popover: StatusBarPopover?
    /// Where the items with a popover are in the bar.
    @State private var anchors: [StatusBarPopover: CGRect] = [:]

    private var look: ThemeStyle.StatusBar { chrome.style.statusBar }

    private var panels: StatusBarPanels {
        StatusBarPanels(
            look: look, ribbon: RibbonMetrics(showsLabels: ribbonLabels, style: chrome.style).width,
            sidebar: sidebarWidth, inspector: inspectorWidth)
    }

    /// The note whose facts the bar shows: not while a view, an attachment or the tasks cover it.
    private var note: OpenNote? {
        session.openAttachmentPath == nil && session.taskView == nil && session.openView == nil ? session.openNote : nil
    }

    /// The attachment whose facts the bar shows, also a file the editor shows (JSON, CSV, a diagram…).
    private var attachmentPath: String? {
        if let note { return session.root.item(at: note.path)?.kind == .attachment ? note.path : nil }
        return session.taskView == nil && session.openView == nil ? session.openAttachmentPath : nil
    }

    private var showsTags: Bool {
        section == .tags && session.taskView == nil && session.openView == nil && session.openAttachmentPath == nil
    }

    /// The name of the format of a file that is no Markdown note.
    static func format(of note: OpenNote) -> String? {
        if note.isCSV { return "CSV" }
        if let data = note.dataFile { return data.formatName }
        return switch note.diagram {
        case .mermaid: "Mermaid"
        case .plantuml: "PlantUML"
        case nil: nil
        }
    }

    var body: some View {
        Group {
            // The limits of the agent and their age move on with the time, also when nothing else changes. Without
            // limits nothing ticks.
            if agent?.quota == nil {
                parts(at: .now)
            } else {
                TimelineView(.periodic(from: .now, by: 30)) { parts(at: $0.date) }
            }
        }
        .chromeFont(11.5)
        .foregroundStyle(chrome.muted)
        .monospacedDigit()
        .lineLimit(1)
        .frame(height: Self.height)
        .overlay(alignment: .top) { ThinDivider(palette: chrome) }
        .coordinateSpace(.named(Self.space))
        .popover(item: $popover, attachmentAnchor: .rect(.rect(anchor)), arrowEdge: .top) { shown in
            // A window of its own: the palette of the page, not the colors of the status bar it opens from.
            popoverContent(shown).solidPopover()
        }
        .modifier(DebugSyncOpening(session: session) { popover = .sync })
        .background { loaders }
        .onChange(of: note?.path) { if popover == .words { popover = nil } }
        .onChange(of: attachmentPath) { if popover == .attachmentUsers { popover = nil } }
        .onChange(of: session.indexProblems.isEmpty) { if popover == .indexingProblems { popover = nil } }
        .task(id: note?.text) {
            guard let text = note?.text else { return }
            // Typing does not count on every key: the numbers follow after a short pause, off the main thread.
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            counts = await Task.detached(priority: .utility) { Counts(text: text) }.value
        }
        .task(id: note?.status == .saving) {
            // A save takes a moment after every pause in typing: only a slow one is worth a word.
            isSavingLong = false
            guard note?.status == .saving else { return }
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            isSavingLong = true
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

    @ViewBuilder private var loaders: some View {
        if showsTags { TagStatisticsLoader(session: session, statistics: $tags) }
        if let path = attachmentPath {
            AttachmentStatusLoader(session: session, path: path, saveStatus: note?.status, status: $attachment).id(path)
        }
    }

    // MARK: Parts

    private func parts(at now: Date) -> some View {
        HStack(spacing: 0) {
            Color.clear.frame(width: panels.ribbon)
            if let width = panels.sidebar {
                row([.vault], at: now).frame(width: width).statusBarPart(.vault, content: session.columnContent)
                panelLine
            }
            row(panels.center, at: now).frame(maxWidth: .infinity)
                .statusBarPart(.content, content: session.columnContent)
            if let width = panels.inspector {
                panelLine
                row([.agent], at: now).frame(width: width).statusBarPart(.agent, content: session.columnContent)
            }
        }
    }

    /// The line beside a panel goes on to the bottom edge where the bar has its colors.
    @ViewBuilder private var panelLine: some View {
        if look == .panels { ThinDivider(.vertical, palette: chrome) }
    }

    private func row(_ parts: [StatusBarPart], at now: Date) -> some View {
        let summary = agent?.quotaSummary(at: now)
        let view = session.index == nil ? nil : session.openView.flatMap { ViewSummary.make(for: $0) }
        return StatusBarRow(items: parts.flatMap { items(of: $0, view: view, hasLimits: summary != nil) }) { fit in
            HStack(spacing: 12) {
                if parts.contains(.vault) { vault(fit) }
                if parts.contains(.content) {
                    if parts.contains(.vault), hasContent {
                        ThinDivider(.vertical, palette: chrome).frame(height: 12)
                    }
                    content(fit, view: view)
                }
                if parts != [.agent] { Spacer(minLength: 0) }
                if parts.contains(.agent), let agent {
                    AgentStatusItem(model: agent, summary: summary, now: now, fit: fit) { showCard(.agent) }
                }
                if parts == [.agent] { Spacer(minLength: 0) }
            }
            .padding(.horizontal, 8)
        }
    }

    private var hasContent: Bool {
        note != nil || attachmentPath != nil || session.taskView != nil || session.openView != nil || showsTags
    }

    /// What a part shows now that can leave it.
    private func items(of part: StatusBarPart, view: ViewSummary?, hasLimits: Bool) -> [StatusBarItem] {
        switch part {
        case .vault:
            var items: [StatusBarItem] = session.indexProblems.isEmpty ? [] : [.indexingProblems]
            if let git, git.availability != .noRepository {
                items += [.gitChanges, .gitBranch, .gitConflictsText]
            }
            let failure = IndexingStatus.failure(of: session)
            if failure == nil, IndexingStatus.work(of: session) != nil { items += [.indexingBar, .indexingText] }
            if session.syncIndicator.isProblem {
                items += [.indexingSpinner, .gitConflicts]
                if failure != nil { items.append(.syncProblemText) }
            } else {
                items.append(.syncText)
            }
            return items
        case .content:
            if session.taskView != nil { return [.doneTasks, .notableTasks, .todayTasks, .openTasks] }
            if view != nil { return [.doneTasks, .notableTasks, .filter, .undatedTasks, .openTasks] }
            var items: [StatusBarItem] = []
            if attachmentPath != nil { items += [.attachmentDates, .attachmentDetails, .attachmentUsage] }
            if showsTags { items += [.tagsWithTasks, .taggedNotes, .mostUsedTag, .tags] }
            guard let note else { return items }
            items += [.cursor, .backlinksText, .backlinks, .format]
            if case .failed = note.status { items.append(.words) }
            return items
        case .agent:
            return hasLimits ? [.limitReset, .limitRefresh, .limitWindow, .limitContext] : []
        }
    }

    @ViewBuilder private func vault(_ fit: StatusBarFit) -> some View {
        let failure = IndexingStatus.failure(of: session)
        let work = failure == nil ? IndexingStatus.work(of: session) : nil
        let indicator = session.syncIndicator
        if let failure {
            StatusProblemBadge(title: "Index error")
                .help(Text("The index of the vault has a problem: \(failure)"))
        }
        SyncStatusItem(
            indicator: indicator,
            // A problem says so in words, a healthy synchronization makes room for the running index.
            showsText: indicator.isProblem
                ? failure == nil || fit.shows(.syncProblemText) : work == nil && fit.shows(.syncText)
        ) {
            toggle(.sync)
        }
        .modifier(anchoring(.sync))
        if let work, fit.shows(.indexingSpinner) {
            IndexWorkBadge(work: work, showsText: fit.shows(.indexingText), showsBar: fit.shows(.indexingBar))
        }
        if !session.indexProblems.isEmpty, fit.shows(.indexingProblems) {
            IndexProblemsButton(count: session.indexProblems.count) { toggle(.indexingProblems) }
                .modifier(anchoring(.indexingProblems))
        }
        if let git { GitStatusItem(model: git, fit: fit) }
    }

    @ViewBuilder private func content(_ fit: StatusBarFit, view: ViewSummary?) -> some View {
        if let note { noteItems(note, fit) }
        if let path = attachmentPath, attachment.path == path {
            AttachmentStatusItems(status: attachment, fileOnly: note != nil, fit: fit) { toggle(.attachmentUsers) }
                .modifier(anchoring(.attachmentUsers))
        }
        if session.taskView != nil {
            TaskStatisticsItems(session: session, fit: fit)
        } else if let view {
            ViewStatusItems(session: session, summary: view, fit: fit)
        } else if showsTags, session.index != nil, let tags, !tags.isEmpty {
            if note != nil, fit.shows(.tags) { ThinDivider(.vertical, palette: chrome).frame(height: 12) }
            TagStatisticsItems(statistics: tags, fit: fit, openTag: openTag)
        }
    }

    @ViewBuilder private func noteItems(_ note: OpenNote, _ fit: StatusBarFit) -> some View {
        if case .failed(let message) = note.status {
            StatusProblemBadge(title: "Not saved").help(message)
        }
        if let format = Self.format(of: note), fit.shows(.format) { Text(verbatim: format) }
        if fit.shows(.words) {
            StatusItemButton(
                help: "Show the lines, the characters and whether the note is saved", action: { toggle(.words) },
                label: { Text("\(counts.words) words") }
            )
            .modifier(anchoring(.words))
        }
        if showsBacklinks(of: note), fit.shows(.backlinks) {
            StatusItemButton(
                help: "Show the backlinks of the note", action: { showCard(.links) },
                label: {
                    HStack(spacing: 3) {
                        AppIconView(.link, size: 11.5)
                        if fit.shows(.backlinksText) {
                            Text("\(backlinks) backlinks")
                        } else {
                            Text(verbatim: backlinks.formatted())
                        }
                    }
                }
            )
            .accessibilityLabel(Text("\(backlinks) backlinks"))
        }
        if mode != .preview, fit.shows(.cursor) { CursorPositionText(note: note) }
        if isSavingLong { Text("Saving…") }
    }

    // MARK: Popovers

    private var anchor: CGRect { popover.flatMap { anchors[$0] } ?? .zero }

    private func toggle(_ item: StatusBarPopover) { popover = popover == item ? nil : item }

    private func anchoring(_ item: StatusBarPopover) -> StatusBarAnchor {
        StatusBarAnchor(space: Self.space) { anchors[item] = $0 }
    }

    @ViewBuilder private func popoverContent(_ item: StatusBarPopover) -> some View {
        switch item {
        case .sync: SyncStatusPopover(session: session) { popover = nil }
        case .words: if let note { NoteCountsPopover(counts: counts, status: note.status) }
        case .indexingProblems: IndexProblemsPopover(problems: session.indexProblems)
        case .attachmentUsers:
            AttachmentUsersPopover(users: attachment.users ?? []) { path in
                popover = nil
                session.open(path)
            }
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
}

/// Line and column of the cursor. A view of its own: a move of the cursor renders this text and nothing else.
private struct CursorPositionText: View {
    let note: OpenNote

    var body: some View {
        Text("Ln \(note.cursor.line), Col \(note.cursor.column)")
    }
}

/// The items of the bar that open a popover.
enum StatusBarPopover: String, Identifiable {
    case sync, words, indexingProblems, attachmentUsers
    var id: String { rawValue }
}

/// Tells the bar where an item is, so that the popover of the bar points at it.
private struct StatusBarAnchor: ViewModifier {
    let space: String
    let report: (CGRect) -> Void

    func body(content: Content) -> some View {
        content.onGeometryChange(for: CGRect.self, of: { $0.frame(in: .named(space)) }, action: report)
    }
}

/// The numbers of the note that are not in the bar, and whether everything is written.
struct NoteCountsPopover: View {
    let counts: WindowStatusBar.Counts
    let status: SaveStatus
    @Environment(\.chrome) private var chrome

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("\(counts.words) words")
            Text("\(counts.lines) lines")
            Text("\(counts.characters) characters")
            ThinDivider(palette: chrome)
            switch status {
            case .saved: Label("Saved", icon: .check)
            case .unsaved, .saving: Text("Saving…")
            case .failed(let message):
                Label("Not saved", icon: .alert).foregroundStyle(chrome.dangerText)
                Text(verbatim: message).foregroundStyle(chrome.muted).fixedSize(horizontal: false, vertical: true)
            }
        }
        .chromeFont(12.5)
        .monospacedDigit()
        .padding(12)
        .frame(width: 200, alignment: .leading)
    }
}

/// A problem in the status bar: an icon and the text in the colors of danger.
struct StatusProblemBadge: View {
    let title: LocalizedStringKey
    var icon = AppIcon.alert
    var showsText = true
    @Environment(\.chrome) private var frameChrome

    private var chrome: ChromePalette { frameChrome.onTint(.danger, alpha: 0.18) }

    var body: some View {
        HStack(spacing: 4) {
            AppIconView(icon, size: 11)
            if showsText { Text(title) }
        }
        .foregroundStyle(chrome.dangerText)
        .padding(.horizontal, 6)
        .frame(height: 20)
        .tintedSurface(in: Capsule(), .danger, alpha: 0.18)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(title))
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
private struct AgentStatusItem: View {
    let model: AgentPanelModel
    let summary: AgentQuotaSummary?
    let now: Date
    let fit: StatusBarFit
    let action: () -> Void

    var body: some View {
        let help = Self.tooltip(Self.help(model.activity), summary, now, model)
        HStack(spacing: 0) {
            StatusItemButton(helpText: help, action: action) {
                HStack(spacing: 6) {
                    AppIconView(Self.symbol(model.activity), size: 12.5).frame(width: 14)
                    if let text = summary.flatMap({ AgentQuotaText.compact($0.fitting(fit), now: now) }) {
                        Text(verbatim: text)
                    }
                }
            }
            .accessibilityLabel(help)
            if let summary, fit.shows(.limitRefresh) {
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

    private static func tooltip(
        _ activity: LocalizedStringKey, _ summary: AgentQuotaSummary?, _ now: Date, _ model: AgentPanelModel
    ) -> Text {
        guard let summary else { return Text(activity) }
        let detail = AgentQuotaText.detail(summary, now: now, canRefresh: model.canRefreshQuota)
        return Text("\(Text(activity))\n\(detail)")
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
