import SharedUI
import SwiftUI
import ThemeKit

/// The facts of the open attachment in the status bar (docs/09): the kind, the size of the picture or the pages and
/// lines, the size of the file and its dates, and the button with the number of notes that use it; a click lists them
/// and a row opens the note. The file is read off the main thread, only for the open attachment.
struct AttachmentStatusItems: View {
    let session: VaultSession
    let path: String
    /// A file the editor shows (JSON, CSV, a diagram…): the bar of the note says its kind and lines already.
    var fileOnly = false
    /// The state of saving of that file: the size and the date are read again when it changes (after a save).
    var saveStatus: SaveStatus?
    @Environment(\.locale) private var locale
    @State private var facts: AttachmentFacts?
    @State private var users: [AttachmentUser]?
    @State private var shown = false

    private struct FactsKey: Hashable {
        let path: String
        let generation: Int
        let saved: String
        let index: Int
    }

    private struct UsersKey: Hashable {
        let path: String
        let revision: Int
        let ready: Bool
    }

    private var factsKey: FactsKey {
        FactsKey(
            path: path, generation: session.attachmentGeneration, saved: String(describing: saveStatus),
            index: fileOnly ? session.indexRevision : 0)
    }

    var body: some View {
        HStack(spacing: 12) {
            if let facts { Text(verbatim: AttachmentFactsText.text(facts, locale: locale, fileOnly: fileOnly)) }
            if let users { usage(users) }
        }
        .task(id: factsKey) {
            let read = await session.attachmentFacts(for: path)
            guard !Task.isCancelled else { return }
            facts = read
        }
        .task(id: UsersKey(path: path, revision: session.indexRevision, ready: session.indexState == .ready)) {
            // The index is written in batches while it is built: until the first run is done the count would be wrong.
            guard session.indexState == .ready else {
                users = nil
                return
            }
            let found = await session.notesUsingAttachment(path)
            guard !Task.isCancelled else { return }
            users = found
        }
    }

    @ViewBuilder private func usage(_ users: [AttachmentUser]) -> some View {
        let label = AttachmentFactsText.usage(count: users.count, locale: locale)
        if users.isEmpty {
            Text(verbatim: label)
        } else {
            StatusItemButton(
                help: "Show the notes that use the attachment", action: { shown = true },
                label: { Text(verbatim: label) }
            )
            .popover(isPresented: $shown, arrowEdge: .top) {
                list(users)
                    // A window of its own: the palette of the page, not the colors of the status bar it opens from.
                    .solidPopover()
            }
        }
    }

    private func list(_ users: [AttachmentUser]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Notes that use the attachment").font(.headline)
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(users.prefix(200)) { user in
                        Button {
                            shown = false
                            session.open(user.path)
                        } label: {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(verbatim: user.title).font(.callout).lineLimit(1)
                                Text(verbatim: user.path).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 3)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    if users.count > 200 {
                        Text("and \(users.count - 200) more").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .frame(maxHeight: 260)
        }
        .padding(12)
        .frame(width: 380)
    }
}
