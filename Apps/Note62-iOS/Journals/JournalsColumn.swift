import SharedUI
import SwiftUI
import VaultKit

/// The journals of the vault (ADR 0015) and New Journal. A column of the iPad, a screen of the iPhone.
struct JournalsColumn: View {
    let session: VaultSession
    /// The journal that is shown beside the list.
    var selected: String?
    /// Shows the journal at a path.
    let open: (String) -> Void
    @State private var model: JournalsModel
    @State private var settings: JournalSettingsModel?
    @Environment(\.themePalette) private var palette

    init(session: VaultSession, selected: String? = nil, open: @escaping (String) -> Void) {
        self.session = session
        self.selected = selected
        self.open = open
        _model = State(initialValue: JournalsModel(session: session))
    }

    /// What the list depends on. The folders of the root are named too: an empty journal changes nothing in the index.
    private struct ListKey: Equatable {
        let folders: [String]
        let protected: Set<String>
        let revision: Int
        let refreshed: Int
    }

    /// Counts how often a sheet of the list has changed something.
    @State private var refreshed = 0

    private var key: ListKey {
        ListKey(
            folders: session.root.children.filter(\.isFolder).map(\.id), protected: session.lockedFolders,
            revision: session.indexRevision, refreshed: refreshed)
    }

    var body: some View {
        List {
            if model.list?.isDamaged == true { damaged }
            ForEach(model.journals) { journal in
                JournalRow(
                    session: session, journal: journal, count: model.entryCounts[journal.id],
                    isSelected: journal.path == selected, open: { open(journal.path) },
                    editSettings: { editSettings(of: journal.path) }
                )
                // The state of a protected journal stands in place of the count.
                .task(id: journal.isProtected ? nil : session.root.item(at: journal.path)) {
                    if !journal.isProtected { await model.loadEntryCount(of: journal) }
                }
            }
            if let list = model.list, !list.isDamaged, model.journals.isEmpty {
                Text("There are no journals in this vault yet. Tap New Journal to make the first one.")
                    .font(.footnote)
                    .foregroundStyle(palette.muted)
                    .padding(.vertical, 8)
                    .journalRow(selected: false)
            }
        }
        .listStyle(.plain)
        // The list would keep its rows 44 pt high.
        .environment(\.defaultMinListRowHeight, 0)
        .listRowSpacing(0)
        .scrollContentBackground(.hidden)
        .background(palette.underGradient(palette.chrome))
        .overlay { if model.list == nil { ProgressView() } }
        .navigationTitle("Journals")
        .flatBar()
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            FlatToolbarItem(placement: .topBarTrailing) {
                Button {
                    settings = JournalSettingsModel(session: session)
                } label: {
                    NewBarLabel(title: "New Journal", icon: .add)
                }
                .disabled(model.list == nil)
            }
        }
        // A mark that comes from another device or program changes neither the tree nor the index.
        .task { await model.follow() }
        .task(id: key) { await model.refresh() }
        .journalSettings($settings, session: session) { old, path in
            refreshed += 1
            // A new journal is shown at once, a renamed one stays shown.
            if old == nil || old == selected { open(path) }
        }
    }

    private var damaged: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label("The settings of a journal cannot be read", icon: .alert).foregroundStyle(palette.danger)
            Text("A journal may be missing here. Agents have no access to this vault until its settings can be read.")
                .font(.footnote)
                .foregroundStyle(palette.muted)
        }
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
        .journalRow(selected: false)
    }

    private func editSettings(of path: String) {
        Task {
            guard let read = await session.journalSettings(of: path) else {
                refreshed += 1
                return
            }
            settings = JournalSettingsModel(session: session, settings: read)
        }
    }
}

extension View {
    /// The place of a row in the list of journals and in the list of entries.
    func journalRow(selected: Bool) -> some View {
        listRowInsets(EdgeInsets(top: 0, leading: 14, bottom: 0, trailing: 14))
            .listRowSeparator(.hidden)
            .listRowBackground(RowBackground(selected: selected))
    }
}

/// One journal: its name, and how many entries it has or, for a protected one, whether it is locked.
private struct JournalRow: View {
    let session: VaultSession
    let journal: Journal
    let count: Int?
    let isSelected: Bool
    let open: () -> Void
    let editSettings: () -> Void
    @ScaledMetric(relativeTo: .body) private var treeHeight = TreeRowMetrics.height
    @Environment(\.themePalette) private var palette

    var body: some View {
        Button(action: open) {
            HStack(spacing: 8) {
                AppIconView(journal.isProtected ? .lock : .journal)
                    .foregroundStyle(isSelected ? palette.accentText : palette.muted)
                    .iconColumn()
                    .accessibilityHidden(true)
                Text(verbatim: journal.name)
                    .fontWeight(isSelected ? .semibold : .regular)
                    .lineLimitForTextSize()
                Spacer(minLength: 4)
                detail.font(.footnote).foregroundStyle(palette.muted)
            }
            .frame(maxWidth: .infinity, minHeight: treeHeight, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(isSelected ? palette.accentText : palette.text)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .journalRow(selected: isSelected)
        .rowContextMenu(title: journal.name, icon: .journal) {
            Button(action: open) {
                Label("Open", icon: .journal)
            }
            Button(action: editSettings) {
                Label("Journal Settings…", icon: .settings)
            }
            JournalExportButton(session: session, journal: journal.path)
        }
    }

    @ViewBuilder private var detail: some View {
        if journal.isProtected {
            if session.canRead(journal.path) { Text("unlocked") } else { Text("locked") }
        } else if let count {
            Text(count, format: .number)
                .monospacedDigit()
                .accessibilityLabel(Text("\(count) entries"))
        }
    }
}
