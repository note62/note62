#if os(macOS)
import IconKit
import IconKitUI
import SwiftUI
import ThemeKit

/// What the list of journals depends on. The folders of the root are named too: an empty journal changes nothing in
/// the index, and the marks are not in it at all.
struct JournalListKey: Equatable {
    let session: ObjectIdentifier
    let folders: [String]
    let protected: Set<String>
    let revision: Int
    let marks: Int
    /// What was read: two readings may overlap, and only the last one fills the list.
    let journals: [Journal]

    @MainActor init(_ session: VaultSession, _ model: JournalsModel) {
        self.session = ObjectIdentifier(session)
        folders = session.root.children.filter(\.isFolder).map(\.id)
        protected = session.lockedFolders
        revision = session.indexRevision
        marks = model.marksRevision
        journals = model.journals
    }
}

/// The section Journals of the left panel (ADR 0015, docs/09): the journals by name with the number of their entries,
/// and New Journal as the last row.
public struct JournalSidebarList: View {
    private let session: VaultSession
    private let model: JournalsModel
    private let create: () -> Void
    private let editSettings: (String) -> Void
    @Environment(\.themePalette) private var palette

    public init(
        session: VaultSession, model: JournalsModel, create: @escaping () -> Void,
        editSettings: @escaping (String) -> Void
    ) {
        self.session = session
        self.model = model
        self.create = create
        self.editSettings = editSettings
    }

    public var body: some View {
        ScrollView { rows.padding(.horizontal, 6).padding(.vertical, 8) }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .task { await model.follow() }
            .task(id: JournalListKey(session, model)) {
                await model.refresh()
                // The word about the lock stands in place of the number at a protected journal.
                for journal in model.journals where !journal.isProtected {
                    if Task.isCancelled { return }
                    await model.loadEntryCount(of: journal)
                }
            }
    }

    var rows: some View {
        VStack(alignment: .leading, spacing: 1) {
            if model.list?.isDamaged == true { damaged }
            ForEach(model.journals) { journal in
                JournalListRow(
                    title: Text(verbatim: journal.name), icon: nil,
                    isSelected: session.shownJournalPath == journal.path
                ) {
                    session.showJournal(atPath: journal.path)
                } detail: {
                    detail(of: journal)
                }
                .contextMenu {
                    Button("Open") { session.showJournal(atPath: journal.path) }
                    Button("Journal Settings…") { editSettings(journal.path) }
                    JournalExportButton(session: session, journal: journal.path)
                }
            }
            if model.list != nil {
                JournalListRow(title: Text("New Journal"), icon: .add, isSelected: false, action: create) {
                    EmptyView()
                }
            }
        }
    }

    @ViewBuilder private func detail(of journal: Journal) -> some View {
        if journal.isProtected {
            if session.locks.state == .unlocked { Text("unlocked") } else { Text("locked") }
        } else if let count = model.entryCounts[journal.id] {
            Text(count, format: .number).monospacedDigit().accessibilityLabel(Text("\(count) entries"))
        }
    }

    private var damaged: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label("The settings of a journal cannot be read", icon: .alert)
                .font(palette.font(12))
                .foregroundStyle(palette.dangerText)
            Text("A journal may be missing here. Agents have no access to this vault until its settings can be read.")
                .font(palette.font(11))
                .foregroundStyle(palette.muted)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(8)
        .accessibilityElement(children: .combine)
    }
}

/// A row in the look of the other sections of the panel.
private struct JournalListRow<Detail: View>: View {
    let title: Text
    let icon: AppIcon?
    let isSelected: Bool
    let action: () -> Void
    @ViewBuilder let detail: Detail
    @Environment(\.themePalette) private var palette
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let icon {
                    AppIconView(icon, size: 13)
                        .foregroundStyle(isSelected ? palette.accentText : palette.muted)
                        .accessibilityHidden(true)
                }
                title.lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                detail.font(palette.font(11.5)).foregroundStyle(palette.muted)
            }
            .font(palette.font(12.5, isSelected ? .semibold : .regular))
            .foregroundStyle(isSelected ? palette.accentText : palette.text)
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(isSelected ? palette.accentSoft : (hovering ? palette.hover : .clear))
            )
            .contentShape(Rectangle())
            .accessibilityElement(children: .combine)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
#endif
