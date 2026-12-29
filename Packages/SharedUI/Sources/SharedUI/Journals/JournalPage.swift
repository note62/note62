#if os(macOS)
import SwiftUI
import ThemeKit

/// The page of a journal in the middle column of the Mac (ADR 0015, docs/09): its name, the settings and how many
/// entries it has.
///
/// The one who shows it gives it `.id(path)`.
public struct JournalPage: View {
    private let session: VaultSession
    private let path: String
    private let model: JournalsModel
    private let editSettings: (String) -> Void
    @Environment(\.themePalette) private var environmentPalette

    public init(
        session: VaultSession, path: String, model: JournalsModel, editSettings: @escaping (String) -> Void
    ) {
        self.session = session
        self.path = path
        self.model = model
        self.editSettings = editSettings
    }

    private var palette: ThemePalette { environmentPalette.scoped(to: .page) }
    private var journal: Journal? { model.journals.first { $0.path == path } }

    public var body: some View {
        Group {
            if let journal {
                header(journal)
            } else if model.list == nil {
                // A restored tab comes before the first read.
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView {
                    Text("This journal is not here any more").font(palette.font(15, .semibold))
                } description: {
                    Text("Its folder was moved or deleted, or its settings cannot be read.").font(palette.font(13))
                }
                .foregroundStyle(palette.muted)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(palette.areaBackground)
        .foregroundStyle(palette.text)
        .task { await model.follow() }
        .task(id: JournalListKey(session, model)) {
            await model.refresh()
            if let journal, !journal.isProtected { await model.loadEntryCount(of: journal) }
        }
    }

    private func header(_ journal: Journal) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(verbatim: journal.name)
                    .font(palette.font(18, .semibold))
                    .lineLimit(2)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                Button("Settings") { editSettings(journal.path) }
                    .buttonStyle(AppButtonStyle(.secondary, palette: palette))
            }
            Group {
                if journal.isProtected {
                    if session.locks.state == .unlocked { Text("unlocked") } else { Text("locked") }
                } else {
                    // The line keeps its height until the entries are counted.
                    if let count = model.entryCounts[journal.id] {
                        Text("\(count) entries")
                    } else {
                        Text(verbatim: " ")
                    }
                }
            }
            .font(palette.font(12))
            .foregroundStyle(palette.muted)
            ThinDivider(palette: palette).padding(.top, 8)
        }
        .padding(20)
    }
}
#endif
