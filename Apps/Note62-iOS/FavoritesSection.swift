import SharedUI
import SwiftUI
import VaultKit

/// The "Favorites" section of the first column (docs/09): only with a favorite, or with a list that cannot be read or
/// saved. The order is the user's own (rows move), by name or by the last change, as on the Mac.
struct FavoritesSection: View {
    let session: VaultSession
    /// A file the editor here cannot show; without it Quick Look of the window shows it.
    var openFile: ((String) -> Void)?
    /// The note is shown (in a narrow window the columns are a stack).
    let showNote: () -> Void
    /// Without it (the iPhone) the bar of the screen names the list and has its sort order.
    var showsHeader = true
    @AppStorage(VaultSession.favoritesSortKey) private var sortRaw = FavoriteOrder.custom.rawValue
    @State private var modified: [String: Date] = [:]
    @Environment(\.listsBesideNote) private var besideNote
    @Environment(\.themePalette) private var palette

    private var order: FavoriteOrder { FavoriteOrder(rawValue: sortRaw) ?? .custom }

    /// What the times of the files depend on: they are read again when the list, the files or the order change.
    private struct ModifiedKey: Equatable {
        let paths: [String]
        let revision: Int
        let order: FavoriteOrder
    }

    var body: some View {
        switch session.favoritesSectionContent {
        case .hidden:
            EmptyView()
        case .unreadable:
            Section {
                notice(
                    title: "The favorites cannot be read",
                    text:
                        "The list of favorites of this vault is damaged or newer than this app. It was left as it is.")
            } header: {
                if showsHeader { SectionTitle("Favorites") }
            }
        case .list(_, let writeFailed):
            Section {
                rows
                if writeFailed { notice(title: "The favorites could not be saved.") }
            } header: {
                if showsHeader { header }
            }
        }
    }

    private var rows: some View {
        let paths = session.sortedFavorites(by: order, modified: modified)
        let custom = order == .custom
        return ForEach(Array(paths.enumerated()), id: \.element) { index, path in
            FavoriteRow(
                session: session, path: path, isSelected: session.openNotePath == path, open: { open(path) },
                moveUp: custom && index > 0
                    ? { session.moveFavorite(in: paths, from: index, to: index - 1) } : nil,
                moveDown: custom && index < paths.count - 1
                    ? { session.moveFavorite(in: paths, from: index, to: index + 2) } : nil)
        }
        .onMove(
            perform: custom
                ? { source, destination in
                    guard let first = source.first else { return }
                    session.moveFavorite(in: paths, from: first, to: destination)
                } : nil
        )
        .task(id: ModifiedKey(paths: session.favoritePaths, revision: session.indexRevision, order: order)) {
            modified = order == .modified ? await session.modifiedDates(of: session.favoritePaths) : [:]
        }
    }

    private var header: some View {
        HStack {
            SectionTitle("Favorites")
            Spacer()
            Menu {
                FavoritesSortPicker()
            } label: {
                AppIconView(.sort, size: 14.5)
                    .foregroundStyle(palette.muted)
                    .frame(minWidth: 44, minHeight: 32)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(Text("Sort"))
        }
    }

    private func notice(title: LocalizedStringKey, text: LocalizedStringKey? = nil) -> some View {
        HStack(alignment: .top, spacing: 8) {
            AppIconView(.alert)
                .foregroundStyle(palette.muted)
                .iconColumn()
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.footnote.weight(.semibold)).foregroundStyle(palette.text)
                if let text { Text(text).font(.footnote).foregroundStyle(palette.muted) }
            }
        }
        .accessibilityElement(children: .combine)
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
    }

    /// The same as a tap in the list of notes. A file the editor here cannot show (a diagram, CSV, data file) opens in
    /// Quick Look, like a link to it.
    private func open(_ path: String) {
        guard session.root.item(at: path)?.opensInEditor == true else {
            if let openFile { openFile(path) } else { session.attachmentOpener?(path) }
            return
        }
        session.openFromList(path, besideList: besideNote) { session.select(path) }
        showNote()
    }
}

/// The order of the favorites, in the header of the section or in the bar of the screen.
struct FavoritesSortPicker: View {
    @AppStorage(VaultSession.favoritesSortKey) private var sortRaw = FavoriteOrder.custom.rawValue

    var body: some View {
        Picker("Sort", selection: $sortRaw) {
            Text("Custom order").tag(FavoriteOrder.custom.rawValue)
            Text("Name (A to Z)").tag(FavoriteOrder.name.rawValue)
            Text("Last modified (newest first)").tag(FavoriteOrder.modified.rawValue)
        }
    }
}

/// One favorite: the icon of the kind of the file, the name and, muted, the folder.
private struct FavoriteRow: View {
    let session: VaultSession
    let path: String
    let isSelected: Bool
    let open: () -> Void
    let moveUp: (() -> Void)?
    let moveDown: (() -> Void)?
    @Environment(\.themePalette) private var palette
    @Environment(\.rowsHaveSwipes) private var hasSwipes

    private var item: TreeItem? { session.root.item(at: path) }
    private var folder: String { VaultPath.parent(of: path) }

    /// Swipe actions are drawn beside the row, not on the gradient behind it.
    private var page: ThemePalette { palette.scoped(to: .page) }

    var body: some View {
        Button(action: open) {
            HStack(spacing: 8) {
                AppIconView(session.noteIcon(item?.favoriteIcon ?? .note, atPath: path))
                    .foregroundStyle(isSelected ? palette.accentText : palette.muted)
                    .iconColumn()
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 0) {
                    Text(verbatim: item?.displayName ?? VaultPath.name(of: path))
                        .fontWeight(isSelected ? .semibold : .regular)
                        .lineLimitForTextSize()
                    if !folder.isEmpty {
                        Text(verbatim: folder)
                            .font(.caption)
                            .foregroundStyle(palette.rowMuted(isSelected: isSelected))
                            .lineLimitForTextSize()
                            .truncationMode(.head)
                    }
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(isSelected ? palette.accentText : palette.text)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .listRowInsets(EdgeInsets(top: 0, leading: 14, bottom: 0, trailing: 14))
        .listRowSeparator(.hidden)
        .listRowBackground(RowBackground(selected: isSelected))
        .swipeActions(edge: .trailing) { if hasSwipes { removeButton.tint(page.accent) } }
        .rowContextMenu(
            title: item?.displayName ?? VaultPath.name(of: path), icon: session.noteIcon(.note, atPath: path)
        ) {
            Button(action: open) {
                Label("Open", icon: .note)
            }
            PrintFileButton(session: session, path: path)
            if let moveUp {
                Button(action: moveUp) {
                    Label("Move Up", icon: .chevronUp)
                }
            }
            if let moveDown {
                Button(action: moveDown) {
                    Label("Move Down", icon: .chevronDown)
                }
            }
            Divider()
            removeButton
        }
    }

    private var removeButton: some View {
        Button {
            session.setFavorite(path, false)
        } label: {
            Label("Remove from Favorites", icon: .favoriteFilled)
        }
        .disabled(!session.canChangeFavorites)
    }
}
