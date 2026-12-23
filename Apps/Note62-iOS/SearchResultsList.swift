import SharedUI
import SwiftUI

/// The results of the vault search (full text in the index, with `tag:` and `path:`) as rows of a `List`: the
/// first column of the tablet and the search tab of the phone show them.
struct SearchResultsList: View {
    let search: VaultSearchModel
    /// A tap on a result.
    let open: (SearchResult) -> Void
    /// The tablet closes the search field after a tap; the phone keeps the results to come back to.
    var dismissesSearch = false
    @Environment(\.dismissSearch) private var dismissSearch
    @Environment(\.themePalette) private var palette

    var body: some View {
        switch search.phase {
        case .idle:
            EmptyView()
        case .searching where search.results.isEmpty:
            ProgressView().frame(maxWidth: .infinity)
        case .noResults:
            message("No results")
        case .unavailable:
            message("Search is not available for this vault.")
        case .failed(let text):
            row(Text(verbatim: text))
        case .searching, .results:
            ForEach(search.results) { result in
                Button {
                    open(result)
                    if dismissesSearch { dismissSearch() }
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(result.title).fontWeight(.semibold).foregroundStyle(palette.text)
                        if !result.snippet.isEmpty {
                            Text(result.attributedSnippet)
                                .font(.footnote)
                                .foregroundStyle(palette.muted)
                                .lineLimitForTextSize(2)
                        }
                        if !result.folder.isEmpty {
                            Text(result.folder).font(.caption2).foregroundStyle(palette.faint)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .listRowSeparatorTint(palette.border)
                .listRowBackground(Color.clear)
            }
        }
    }

    private func message(_ text: LocalizedStringKey) -> some View {
        row(Text(text))
    }

    private func row(_ text: Text) -> some View {
        text
            .foregroundStyle(palette.muted)
            .frame(maxWidth: .infinity)
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
    }
}
