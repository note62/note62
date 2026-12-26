import SharedUI
import SwiftUI

/// The tags of the vault with the number of notes (docs/09), sorted by frequency or by name as on the Mac. A tap shows
/// the notes with the tag by the search.
struct TagsColumn: View {
    let session: VaultSession
    let openTag: (String) -> Void
    /// `nil` until the index was read, so the empty text does not flash.
    @State private var tags: [VaultTag]?
    @AppStorage("tagsSort") private var sortRaw = TagSortOrder.frequency.rawValue
    @Environment(\.themePalette) private var palette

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
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(palette.text)
                .listRowInsets(EdgeInsets(top: 0, leading: 14, bottom: 0, trailing: 14))
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(palette.underGradient(palette.background))
        .overlay {
            if tags?.isEmpty == true && !session.isLoading {
                ContentUnavailableView(
                    "No tags", icon: .tag,
                    description: Text("Tags of notes and tasks, like #home, show up here."))
            }
        }
        .navigationTitle("Tags")
        .flatBar()
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            FlatToolbarItem(placement: .topBarTrailing) {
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
        .task(id: session.indexRevision) { tags = await session.vaultTags() }
    }
}
