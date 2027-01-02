import SharedUI
import SwiftUI

/// What came of a tap on a result in a list of the phone.
enum ResultOpening {
    /// The note is the open one.
    case shown
    /// It was deleted or renamed meanwhile: the results stay.
    case missing
    /// Nothing to do in the list: a file is shown in Quick Look over it, or the place is not on screen any more.
    case elsewhere
}

extension VaultSearchModel {
    /// Opens a result tapped in a list of the phone. `owner` is the place of the list: when it is not on screen any more
    /// once the line is found, the note is only remembered by it.
    func open(
        _ result: SearchResult, in session: VaultSession, owner: OpenOwner?, besideList: Bool
    ) async -> ResultOpening {
        let opening = session.beginListOpening(besideList: besideList)
        await OpenOwner.run(owner) { await open(result) }
        let isActive = owner?.isActive() ?? true
        if isActive { session.endListOpening(opening, of: result.path) }
        if session.opensInViewer(result.path) { return .elsewhere }
        if opened(result.path, in: session) { return .shown }
        return isActive ? .missing : .elsewhere
    }
}

/// The results of the vault search (full text in the index, with `tag:` and `path:`) as rows of a `List`: the
/// first column of the tablet and the list of Search in Notes of the phone show them.
struct SearchResultsList: View {
    let search: VaultSearchModel
    /// A tap on a result.
    let open: (SearchResult) -> Void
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
                .rowLine(leading: 16)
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
