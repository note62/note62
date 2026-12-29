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
            if model.list != nil { newJournal }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(palette.underGradient(palette.chrome))
        .overlay { if model.list == nil { ProgressView() } }
        .navigationTitle("Journals")
        .flatBar()
        .navigationBarTitleDisplayMode(.inline)
        .task(id: key) { await model.refresh() }
        .journalSettings($settings, session: session) { old, path in
            refreshed += 1
            // A new journal is shown at once, a renamed one stays shown.
            if old == nil || old == selected { open(path) }
        }
    }

    private var newJournal: some View {
        Button {
            settings = JournalSettingsModel(session: session)
        } label: {
            HStack(spacing: 8) {
                AppIconView(.add).foregroundStyle(palette.accentText).iconColumn().accessibilityHidden(true)
                Text("New Journal")
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(palette.text)
        .journalRow(selected: false)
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
    fileprivate func journalRow(selected: Bool) -> some View {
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
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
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
        }
    }

    @ViewBuilder private var detail: some View {
        if journal.isProtected {
            if session.locks.state == .unlocked { Text("unlocked") } else { Text("locked") }
        } else if let count {
            Text(count, format: .number)
                .monospacedDigit()
                .accessibilityLabel(Text("\(count) entries"))
        }
    }
}

/// The entries of a journal by their days, the newest first. Only the names of the files are read.
struct JournalScreen: View {
    let session: VaultSession
    let path: String
    /// Opens the note of an entry.
    let open: (String) -> Void
    /// The journal was renamed (its new path) or is not there any more (`nil`).
    let moved: (String?) -> Void
    @State private var entries: [JournalEntry]?
    @State private var failure: String?
    @State private var settings: JournalSettingsModel?
    @State private var draft: JournalEntryDraft?
    @Environment(\.locale) private var locale
    @Environment(\.themePalette) private var palette

    var body: some View {
        List {
            if entries != nil {
                ActionButton(title: "New Entry", kind: .primary) { draft = session.journalEntryDraft(in: path) }
                    .padding(.vertical, 8)
                    .journalRow(selected: false)
            }
            ForEach(entries ?? []) { entry in
                Button {
                    open(entry.path)
                } label: {
                    Text(verbatim: JournalText.title(of: entry, locale: locale))
                        .lineLimitForTextSize()
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(palette.text)
                .journalRow(selected: false)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(palette.background)
        .overlay { placeholder }
        .navigationTitle(Text(verbatim: VaultPath.name(of: path)))
        .flatBar()
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            FlatToolbarItem(placement: .topBarTrailing) {
                Button("Settings", action: editSettings)
                    .accessibilityLabel(Text("Journal Settings"))
                    .disabled(failure != nil)
            }
        }
        .task(id: session.root.item(at: path)) { await load() }
        .journalSettings($settings, session: session) { _, new in
            if new != path { moved(new) }
        }
        .sheet(item: $draft) { NewEntrySheet(draft: $0).onPagePalette() }
    }

    @ViewBuilder private var placeholder: some View {
        if let failure {
            ContentUnavailableView("The journal cannot be read", icon: .alert, description: Text(verbatim: failure))
        } else if entries == nil {
            ProgressView()
        } else if entries?.isEmpty == true {
            ContentUnavailableView(
                "No entries yet", icon: .journal, description: Text("The first entry can be a single sentence."))
        }
    }

    private func load() async {
        do {
            let read = try await session.journalEntries(of: path)
            guard !Task.isCancelled else { return }
            entries = read
            failure = nil
        } catch {
            guard !Task.isCancelled else { return }
            entries = nil
            failure = JournalText.message(error as? JournalError ?? .other(error.localizedDescription))
        }
    }

    private func editSettings() {
        Task {
            guard let read = await session.journalSettings(of: path) else {
                moved(nil)
                return
            }
            settings = JournalSettingsModel(session: session, settings: read)
        }
    }
}
