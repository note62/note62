import EditorKit
import SharedUI
import SwiftUI
import TasksKit
import ThemeKit
import UIKit
import VaultKit

// "Links and Outline…" of the open note on the iPhone and the iPad (docs/09): what the Mac has in two tabs of the
// right panel. What is listed is the shared logic of the Mac (`OutlineModel`, `NoteReferencesReader`, the backlinks
// of the index).

extension View {
    /// Shows the links and the outline of the open note while `isPresented` is set.
    func linksAndOutline(
        _ isPresented: Binding<Bool>, in session: VaultSession, mode: ViewMode, host: PreviewHost,
        start: LinksAndOutlineTab
    ) -> some View {
        modifier(
            LinksAndOutlinePresentation(
                session: session, isPresented: isPresented, mode: mode, host: host, start: start))
    }
}

private struct LinksAndOutlinePresentation: ViewModifier {
    let session: VaultSession
    @Binding var isPresented: Bool
    let mode: ViewMode
    let host: PreviewHost
    /// The tab the sheet opens on.
    let start: LinksAndOutlineTab
    /// The line to show once the sheet is gone: the editor takes it when nothing covers it.
    @State private var line: EditorLine?

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $isPresented, onDismiss: reveal) {
                LinksAndOutlineSheet(session: session, tab: start) { target in
                    line = target
                    isPresented = false
                }
            }
            // Another note, no note (it was locked or deleted): what the sheet lists is not of this note any more.
            .onChange(of: session.openNote?.path) { isPresented = false }
    }

    private func reveal() {
        guard let target = line else { return }
        line = nil
        revealInNote(line: target, session: session, mode: mode, host: host)
    }
}

enum LinksAndOutlineTab: Hashable {
    case outline
    case links
}

private struct LinksAndOutlineSheet: View {
    let session: VaultSession
    /// Closes the sheet, and shows the line of the note when there is one.
    let close: (EditorLine?) -> Void
    @State private var tab: LinksAndOutlineTab
    @Environment(\.themePalette) private var palette

    init(session: VaultSession, tab: LinksAndOutlineTab, close: @escaping (EditorLine?) -> Void) {
        self.session = session
        self.close = close
        _tab = State(initialValue: tab)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("Show", selection: $tab) {
                    Text("Outline").tag(LinksAndOutlineTab.outline)
                    Text("Links").tag(LinksAndOutlineTab.links)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                .padding(.vertical, 8)
                switch tab {
                case .outline: OutlineList(session: session, close: close)
                case .links: LinksList(session: session, close: close)
                }
            }
            .background(palette.background)
            .navigationTitle("Links and Outline")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { close(nil) } }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationSizing(.form)
    }
}

/// The headings of the note, indented by level.
private struct OutlineList: View {
    let session: VaultSession
    let close: (EditorLine?) -> Void
    @State private var outline = OutlineModel()
    @Environment(\.themePalette) private var palette

    var body: some View {
        Group {
            if outline.items.isEmpty {
                ContentUnavailableView(
                    "No headings", icon: .outline, description: Text("Headings of the note show up here."))
            } else {
                let base = outline.baseLevel
                List(outline.items) { item in
                    Button {
                        close(EditorLine(item.line))
                    } label: {
                        Text(item.title)
                            .fontWeight(item.level == base ? .semibold : .regular)
                            .foregroundStyle(palette.text)
                            .padding(.leading, CGFloat(max(0, item.level - base)) * 16)
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityValue(Text("Level \(item.level)"))
                    .listRowBackground(RowBackground(selected: false))
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onChange(of: session.openNote?.text, initial: true) { outline.update(text: session.openNote?.text ?? "") }
    }
}

/// The three sections of the Links tab of the Mac.
private struct LinksList: View {
    let session: VaultSession
    let close: (EditorLine?) -> Void
    @State private var backlinks = BacklinksResult()
    @State private var loaded = false
    @State private var references = NoteReferences()
    @Environment(\.openURL) private var openURL
    @Environment(\.themePalette) private var palette

    private var notePath: String? { session.openNotePath }

    private struct Reload: Hashable {
        let path: String?
        let revision: Int
        let ready: Bool
    }

    var body: some View {
        List {
            incoming
            outgoing
            web
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .task(id: Reload(path: notePath, revision: session.indexRevision, ready: session.index != nil)) {
            await reload()
        }
        .loadingNoteReferences(of: session, into: $references)
    }

    private func reload() async {
        guard let path = notePath else {
            backlinks = BacklinksResult()
            return
        }
        let fresh = await session.backlinks(for: path)
        guard !Task.isCancelled else { return }
        backlinks = fresh
        loaded = true
    }

    private var incomingNotice: LocalizedStringKey? {
        switch session.backlinksNotice(for: notePath, loaded: loaded) {
        case .indexing: "Indexing…"
        case .noIndex: "The index of the vault is not ready."
        case .lockedNote: "The index does not know the links of locked notes."
        case nil: nil
        }
    }

    private var incoming: some View {
        LinksSection(
            title: "Links to this note", count: incomingNotice == nil ? backlinks.linked.count : nil,
            empty: "No other note links here.", notice: incomingNotice
        ) {
            ForEach(backlinks.linked) { group in
                Button {
                    session.open(group.path, line: group.mentions.first.map { .disk(DiskLine($0.line)) })
                    close(nil)
                } label: {
                    LinkRow(icon: .note, title: group.title)
                }
                .linkRowStyle()
            }
        }
    }

    private var outgoing: some View {
        LinksSection(
            title: "Links from this note", count: references.notes.count,
            empty: "This note does not link to other notes."
        ) {
            ForEach(references.notes) { link in
                Button {
                    activate(link)
                } label: {
                    LinkRow(
                        icon: .note, title: link.title, detail: link.anchor, count: link.count, isBroken: link.isBroken)
                }
                .linkRowStyle()
                .accessibilityLabel(
                    Text(
                        verbatim: link.isBroken
                            ? String(localized: "\(link.title), the note does not exist") : link.title)
                )
                .contextMenu { menu(for: link) }
                if link.isBroken, canCreate(link) {
                    ActionButton(title: "Create Note") { create(link) }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .listRowSeparator(.hidden)
                        .listRowBackground(RowBackground(selected: false))
                }
            }
        }
    }

    private var web: some View {
        LinksSection(title: "Web", count: references.web.count, empty: "This note has no links to the web.") {
            ForEach(references.web) { link in
                Button {
                    if let url = link.openableURL { openURL(url) }
                } label: {
                    LinkRow(
                        icon: .globe, title: link.label ?? link.domain,
                        detail: link.label == nil ? nil : link.domain, count: link.count)
                }
                .linkRowStyle()
                .contextMenu {
                    if let url = link.openableURL {
                        Button {
                            openURL(url)
                        } label: {
                            Label("Open in Browser", icon: .globe)
                        }
                    }
                    Button {
                        UIPasteboard.general.string = link.url
                    } label: {
                        Label("Copy Link", icon: .link)
                    }
                    goToLink(line: link.line)
                }
            }
        }
    }

    /// A link that leads nowhere goes to its place in the note, as a click on it does on the Mac.
    private func activate(_ link: OutgoingNoteLink) {
        if link.isBroken {
            close(EditorLine(link.line))
        } else if session.open(link) {
            close(nil)
        }
    }

    @ViewBuilder private func menu(for link: OutgoingNoteLink) -> some View {
        if link.isBroken {
            if canCreate(link) {
                Button {
                    create(link)
                } label: {
                    Label("Create Note", icon: .note)
                }
            }
        } else {
            Button {
                activate(link)
            } label: {
                Label("Open", icon: .note)
            }
        }
        goToLink(line: link.line)
    }

    private func goToLink(line: Int) -> some View {
        Button {
            close(EditorLine(line))
        } label: {
            Label("Go to Link in Note", icon: .search)
        }
    }

    /// A link that names a place outside the vault has nothing to create.
    private func canCreate(_ link: OutgoingNoteLink) -> Bool {
        notePath.map { link.newNoteSpot(from: $0) != nil } ?? false
    }

    private func create(_ link: OutgoingNoteLink) {
        guard let from = notePath else { return }
        Task { await session.createNote(for: link, from: from) }
    }
}

/// A section with the number of its rows in the title, and a short text instead of the rows when there are none
/// (`notice` is said whatever the count is).
private struct LinksSection<Content: View>: View {
    let title: LocalizedStringKey
    let count: Int?
    let empty: LocalizedStringKey
    var notice: LocalizedStringKey?
    @ViewBuilder let content: Content
    @Environment(\.themePalette) private var palette

    var body: some View {
        Section {
            if let notice {
                message(notice)
            } else if let count, count < 1 {
                message(empty)
            } else {
                content
            }
        } header: {
            HStack(spacing: 6) {
                Text(title)
                if let count { Text(verbatim: CountText.number(count)).monospacedDigit() }
            }
            .foregroundStyle(palette.muted)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
        }
    }

    private func message(_ text: LocalizedStringKey) -> some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(palette.muted)
            .listRowBackground(RowBackground(selected: false))
    }
}

/// An icon, a title, a second line of smaller text and the number of places. Marked when what it points to is
/// missing.
private struct LinkRow: View {
    let icon: AppIcon
    let title: String
    var detail: String?
    var count = 1
    var isBroken = false
    @Environment(\.themePalette) private var palette

    var body: some View {
        HStack(spacing: 8) {
            AppIconView(isBroken ? .alert : icon)
                .foregroundStyle(isBroken ? Color.red : palette.muted)
                .iconColumn()
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .strikethrough(isBroken, color: .red)
                    .foregroundStyle(isBroken ? palette.muted : palette.text)
                    .lineLimitForTextSize()
                if let detail {
                    Text(detail).font(.footnote).foregroundStyle(palette.muted).lineLimitForTextSize()
                }
            }
            Spacer(minLength: 0)
            if count > 1 {
                Text(verbatim: "×" + CountText.number(count))
                    .font(.footnote).monospacedDigit().foregroundStyle(palette.muted)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
    }
}

extension View {
    fileprivate func linkRowStyle() -> some View {
        buttonStyle(.plain).listRowBackground(RowBackground(selected: false))
    }
}
