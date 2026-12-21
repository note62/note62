import AppKit
import EditorKit
import LockKit
import SharedUI
import SwiftUI
import TasksKit
import ThemeKit
import VaultKit

/// What the open note links to, read from its text (not from the index), so it follows the changes that are not saved
/// yet. It is computed off the main thread, and again when the tree of the vault or the aliases change. A change of
/// the text is followed after a short pause; the first reading of a note and a change of the vault are at once.
struct NoteReferencesLoader: ViewModifier {
    let session: VaultSession
    @Binding var references: NoteReferences
    @State private var loadedPath: String?
    @State private var loadedText: String?

    private struct Key: Equatable {
        let path: String?
        let text: String?
        let links: Int
        /// An attachment is shown instead of the note: the references are empty then, and come back with the note.
        let showsNonNote: Bool
    }

    func body(content: Content) -> some View {
        content.task(
            id: Key(
                path: session.openNote?.path, text: session.openNote?.text, links: session.linkRevision,
                showsNonNote: session.showsNonNote)
        ) {
            guard let note = session.openNote, !session.showsNonNote else {
                references = NoteReferences()
                loadedPath = nil
                loadedText = nil
                return
            }
            let text = note.text
            if loadedPath == note.path, loadedText != text { try? await Task.sleep(for: .milliseconds(200)) }
            guard !Task.isCancelled else { return }
            let found = await session.noteReferences(forText: text, note: note.path)
            guard !Task.isCancelled else { return }
            references = found
            loadedPath = note.path
            loadedText = text
        }
    }
}

extension View {
    func loadingNoteReferences(of session: VaultSession, into references: Binding<NoteReferences>) -> some View {
        modifier(NoteReferencesLoader(session: session, references: references))
    }
}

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
        if session.indexState == .building && !loaded { return "Indexing…" }
        if session.index == nil { return "The index of the vault is not ready." }
        if let path = notePath, session.root.item(at: path)?.isLocked == true {
            return "The index does not know the links of locked notes."
        }
        return nil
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
                    PanelLinkRow(icon: .note, title: group.title)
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
                        icon: .note, title: link.title, detail: link.anchor, count: link.count, isBroken: link.isBroken)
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
