import AppKit
import EditorKit
import LockKit
import SharedUI
import SwiftUI
import TasksKit
import ThemeKit
import VaultKit

/// The Links tab (docs/09): three sections. Links to this note (backlinks, from the index), links from this note to
/// other notes and to the web (from the text of the note).
struct LinksPanel: View {
    let session: VaultSession
    let mode: ViewMode
    let host: PreviewHost
    @State private var result = BacklinksResult()
    @State private var loaded = false
    @State private var references = NoteReferences()
    @Environment(\.chrome) private var chrome

    private var notePath: String? { session.openNotePath }

    var body: some View {
        VStack(spacing: 0) {
            PanelHeader(title: "Links")
            if notePath == nil || session.showsNonNote {
                PanelNoNote(session: session).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        incoming
                        outgoing
                        web
                    }
                    .padding(.bottom, 8)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: Reload(path: notePath, revision: session.indexRevision, ready: session.index != nil)) {
            await reload()
        }
        .loadingNoteReferences(of: session, into: $references)
    }

    private struct Reload: Hashable {
        let path: String?
        let revision: Int
        let ready: Bool
    }

    private func reload() async {
        guard let path = notePath else {
            result = BacklinksResult()
            return
        }
        let fresh = await session.backlinks(for: path)
        guard !Task.isCancelled else { return }
        result = fresh
        loaded = true
    }

    // MARK: Links to this note

    private var incomingNotice: LocalizedStringKey? {
        switch session.backlinksNotice(for: notePath, loaded: loaded) {
        case .indexing: "Indexing…"
        case .noIndex: "The index of the vault is not ready."
        case .lockedNote: "The index does not know the links of locked notes."
        case nil: nil
        }
    }

    private var incoming: some View {
        PanelSection(
            id: "links.incoming", title: "Links to this note", count: incomingNotice == nil ? result.linked.count : nil,
            help: "Notes that link to this note with [[…]] or embed it.", empty: "No other note links here.",
            notice: incomingNotice
        ) {
            ForEach(result.linked) { group in
                Button {
                    session.open(group.path, line: group.mentions.first.map { .disk(DiskLine($0.line)) })
                } label: {
                    PanelLinkRow(icon: session.noteIcon(.note, atPath: group.path), title: group.title)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(group.title))
            }
        }
    }

    // MARK: Links from this note

    private var outgoing: some View {
        PanelSection(
            id: "links.outgoing", title: "Links from this note", count: references.notes.count,
            help: "Notes this note links to with [[…]] or a Markdown link, or embeds.",
            empty: "This note does not link to other notes."
        ) {
            ForEach(references.notes) { link in
                Button {
                    activate(link)
                } label: {
                    PanelLinkRow(
                        icon: link.path.map { session.noteIcon(.note, atPath: $0) } ?? .note, title: link.title,
                        detail: link.anchor, count: link.count, isBroken: link.isBroken)
                }
                .buttonStyle(.plain)
                .help(helpText(of: link))
                .accessibilityLabel(
                    Text(
                        verbatim: link.isBroken
                            ? String(localized: "\(link.title), the note does not exist") : link.title)
                )
                .contextMenu { menu(for: link) }
                if link.isBroken, canCreate(link) {
                    Button("Create Note") { create(link) }
                        .buttonStyle(AppButtonStyle(.text, palette: chrome))
                        .padding(.leading, 28).padding(.bottom, 2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private func helpText(of link: OutgoingNoteLink) -> String {
        if link.isBroken {
            return String(localized: "The note does not exist yet. ⌥-click goes to the link in the note.")
        }
        if link.isAmbiguous { return String(localized: "Several notes have this name. The nearest one is opened.") }
        return link.path ?? ""
    }

    private func activate(_ link: OutgoingNoteLink) {
        if optionIsDown || link.isBroken {
            reveal(line: link.line)
        } else {
            session.open(link)
        }
    }

    @ViewBuilder private func menu(for link: OutgoingNoteLink) -> some View {
        if link.isBroken {
            if canCreate(link) { Button("Create Note") { create(link) } }
        } else {
            Button("Open") { session.open(link) }
            Button("Open in New Tab") { session.open(link, inNewTab: true) }
        }
        Button("Go to Link in Note") { reveal(line: link.line) }
    }

    /// A link that names a place outside the vault has nothing to create.
    private func canCreate(_ link: OutgoingNoteLink) -> Bool {
        notePath.map { link.newNoteSpot(from: $0) != nil } ?? false
    }

    private func create(_ link: OutgoingNoteLink) {
        guard let from = notePath else { return }
        Task { await session.createNote(for: link, from: from) }
    }

    // MARK: Web

    private var web: some View {
        PanelSection(
            id: "links.web", title: "Web", count: references.web.count,
            help: "Addresses (https, mailto and others) that this note links to.",
            empty: "This note has no links to the web."
        ) {
            ForEach(references.web) { link in
                Button {
                    activate(link)
                } label: {
                    PanelLinkRow(
                        icon: .globe,
                        title: link.label ?? link.domain, detail: link.label == nil ? nil : link.domain,
                        count: link.count)
                }
                .buttonStyle(.plain)
                .help(link.url)
                .accessibilityLabel(Text(link.label ?? link.domain))
                .contextMenu {
                    if let url = link.openableURL { Button("Open in Browser") { NSWorkspace.shared.open(url) } }
                    Button("Copy Link") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(link.url, forType: .string)
                    }
                    Button("Go to Link in Note") { reveal(line: link.line) }
                }
            }
        }
    }

    private func activate(_ link: WebLink) {
        if optionIsDown {
            reveal(line: link.line)
        } else if let url = link.openableURL {
            NSWorkspace.shared.open(url)
        }
    }

    /// The line of an outgoing link: read from the text of the editor.
    private func reveal(line: Int) {
        revealInNote(line: EditorLine(line), session: session, mode: mode, host: host)
    }
}
