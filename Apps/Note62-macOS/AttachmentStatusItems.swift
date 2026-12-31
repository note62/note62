import SharedUI
import SwiftUI
import ThemeKit

/// What the status bar knows about an attachment.
struct AttachmentStatus {
    var path: String?
    var facts: AttachmentFacts?
    /// The notes that use it; nil until the index is ready.
    var users: [AttachmentUser]?
}

/// The facts of the open attachment in the status bar (docs/09): the kind, the size of the picture or the pages and
/// lines, the size of the file and its dates, and the button with the number of notes that use it; a click lists them.
struct AttachmentStatusItems: View {
    let status: AttachmentStatus
    /// A file the editor shows (JSON, CSV, a diagram…): the note items say its format already.
    let fileOnly: Bool
    let fit: StatusBarFit
    let showUsers: () -> Void
    @Environment(\.locale) private var locale

    var body: some View {
        HStack(spacing: 12) {
            if let facts = status.facts {
                let text = AttachmentFactsText.text(facts.fitting(fit), locale: locale, fileOnly: fileOnly)
                if !text.isEmpty { Text(verbatim: text) }
            }
            if let users = status.users, fit.shows(.attachmentUsage) {
                let label = AttachmentFactsText.usage(count: users.count, locale: locale)
                if users.isEmpty {
                    Text(verbatim: label)
                } else {
                    StatusItemButton(
                        help: "Show the notes that use the attachment", action: showUsers,
                        label: { Text(verbatim: label) })
                }
            }
        }
    }
}

/// Reads the facts of an attachment off the main thread while the bar shows it.
struct AttachmentStatusLoader: View {
    let session: VaultSession
    let path: String
    /// The state of saving of a file the editor shows: the size and the date are read again after a save.
    let saveStatus: SaveStatus?
    @Binding var status: AttachmentStatus

    private struct FactsKey: Hashable {
        let generation: Int
        let saved: String
        let index: Int
    }

    private struct UsersKey: Hashable {
        let revision: Int
        let ready: Bool
    }

    private var factsKey: FactsKey {
        FactsKey(
            generation: session.attachmentGeneration, saved: String(describing: saveStatus),
            index: saveStatus == nil ? 0 : session.indexRevision)
    }

    var body: some View {
        Color.clear
            .onAppear { if status.path != path { status = AttachmentStatus(path: path) } }
            .task(id: factsKey) {
                let read = await session.attachmentFacts(for: path)
                guard !Task.isCancelled, status.path == path else { return }
                status.facts = read
            }
            .task(id: UsersKey(revision: session.indexRevision, ready: session.indexState == .ready)) {
                // The index is written in batches while it is built: until the first run is done the count would be
                // wrong.
                guard session.indexState == .ready else {
                    if status.path == path { status.users = nil }
                    return
                }
                let found = await session.notesUsingAttachment(path)
                guard !Task.isCancelled, status.path == path else { return }
                status.users = found
            }
    }
}

/// The notes that use the attachment; a row opens the note.
struct AttachmentUsersPopover: View {
    let users: [AttachmentUser]
    let open: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Notes that use the attachment").font(.headline)
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(users.prefix(200)) { user in
                        Button {
                            open(user.path)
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
