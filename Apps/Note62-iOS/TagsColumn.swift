import SharedUI
import SwiftUI

/// Tags as a column of the iPad: a tap shows the notes with the tag in the search.
struct TagsColumn: View {
    let session: VaultSession
    let openTag: (String) -> Void

    var body: some View {
        TagRows(session: session, openTag: openTag)
            .navigationTitle("Tags")
            .flatBar()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { FlatToolbarItem(placement: .topBarTrailing) { TagSortMenu() } }
    }
}

struct TagSortMenu: View {
    static let key = "tagsSort"
    @AppStorage(key) private var sortRaw = TagSortOrder.frequency.rawValue

    var body: some View {
        Menu {
            Picker("Sort", selection: $sortRaw) {
                Text("Name (A to Z)").tag(TagSortOrder.name.rawValue)
                Text("Frequency (most notes first)").tag(TagSortOrder.frequency.rawValue)
            }
        } label: {
            Label("Sort", icon: .sort)
        }
    }
}

/// The tags of the vault with the number of notes (docs/09), sorted by frequency or by name as on the Mac. In the column
/// of the iPad and in Notes of the iPhone.
struct TagRows: View {
    let session: VaultSession
    let openTag: (String) -> Void
    /// The list is the screen itself (the phone layout), on the page and as dense as the tree of notes.
    var onPage = false
    /// `nil` until the index was read, so the empty text does not flash.
    @State private var tags: [VaultTag]?
    @AppStorage(TagSortMenu.key) private var sortRaw = TagSortOrder.frequency.rawValue
    @ScaledMetric(relativeTo: .body) private var treeHeight = TreeRowMetrics.height
    @Environment(\.themePalette) private var palette

    private var inset: CGFloat { onPage ? 18 : 14 }

    private var rows: [TagListRow] {
        TagListing.rows(
            vaultTags: tags ?? [], taskTags: [], order: TagSortOrder(rawValue: sortRaw) ?? .frequency)
    }

    var body: some View {
        List {
            ForEach(rows) { row in
                Button {
                    openTag(row.name)
                } label: {
                    HStack(spacing: 8) {
                        Text(verbatim: "#\(row.name)").lineLimitForTextSize()
                        Spacer(minLength: 4)
                        Text(row.noteCount, format: .number)
                            .font(.footnote)
                            .foregroundStyle(palette.muted)
                            .monospacedDigit()
                    }
                    .frame(maxWidth: .infinity, minHeight: onPage ? treeHeight : 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(palette.text)
                .listRowInsets(EdgeInsets(top: 0, leading: inset, bottom: 0, trailing: inset))
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
            }
        }
        .listStyle(.plain)
        // The list would keep its rows 44 pt high.
        .environment(\.defaultMinListRowHeight, onPage ? 0 : 44)
        .scrollContentBackground(.hidden)
        .background(palette.underGradient(palette.background))
        .overlay {
            if tags?.isEmpty == true && !session.isLoading {
                ContentUnavailableView(
                    "No tags", icon: .tag,
                    description: Text("Tags of notes and tasks, like #home, show up here."))
            }
        }
        .task(id: session.indexRevision) { tags = await session.vaultTags() }
    }
}
