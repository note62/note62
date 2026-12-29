#if os(macOS)
import SwiftUI
import ThemeKit
import VaultKit

/// The page of a journal in the middle column of the Mac (ADR 0015, docs/09): the timeline with New Entry, the field of
/// a new entry in its place, and for a protected journal that is closed only the way to unlock it.
///
/// The one who shows it gives it `.id(path)`.
public struct JournalPage<Unlock: View>: View {
    private let session: VaultSession
    private let path: String
    private let model: JournalsModel
    private let isEditingSettings: Bool
    private let editSettings: (String) -> Void
    private let choosePhotos: (@escaping ([URL]) -> Void) -> Void
    private let dayPicker: JournalDayPicker
    private let unlock: Unlock
    /// A picture of a test does not draw what is in a scroll view.
    private var scrolls = true
    /// Made when the page comes on the screen: it follows the vault until it is stopped.
    @State private var timeline: JournalTimelineModel?
    @State private var settings: JournalSettings?
    /// The page shows the journal, so it does not close while it is read (docs/16).
    @State private var showing: UUID?
    @Environment(\.themePalette) private var environmentPalette

    /// - Parameters:
    ///   - isEditingSettings: the settings are open; they are read again when they close.
    ///   - choosePhotos: asks for the photos of an entry and gives their files.
    ///   - unlock: the panel that opens this journal (``UnlockPanelModel/init(session:path:startsWithRecovery:)``).
    public init(
        session: VaultSession, path: String, model: JournalsModel, isEditingSettings: Bool = false,
        editSettings: @escaping (String) -> Void, choosePhotos: @escaping (@escaping ([URL]) -> Void) -> Void,
        dayPicker: @escaping JournalDayPicker, @ViewBuilder unlock: () -> Unlock
    ) {
        self.session = session
        self.path = path
        self.model = model
        self.isEditingSettings = isEditingSettings
        self.editSettings = editSettings
        self.choosePhotos = choosePhotos
        self.dayPicker = dayPicker
        self.unlock = unlock()
    }

    /// The page with a timeline that is read already (tests: pictures are drawn without the life of a view).
    init(
        session: VaultSession, path: String, model: JournalsModel, timeline: JournalTimelineModel?,
        settings: JournalSettings?, @ViewBuilder unlock: () -> Unlock
    ) {
        self.init(
            session: session, path: path, model: model, editSettings: { _ in }, choosePhotos: { _ in },
            dayPicker: { _, _ in AnyView(EmptyView()) }, unlock: unlock)
        _timeline = State(initialValue: timeline)
        _settings = State(initialValue: settings)
        scrolls = false
    }

    private var palette: ThemePalette { environmentPalette.scoped(to: .page) }
    private var journal: Journal? { model.journals.first { $0.path == path } }
    private var isClosed: Bool { timeline?.phase == .locked }

    public var body: some View {
        Group { if scrolls { ScrollView { content } } else { content } }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(palette.areaBackground)
            .foregroundStyle(palette.text)
            .task { await model.follow() }
            .task(id: JournalPageKey(list: JournalListKey(session, model), isEditingSettings: isEditingSettings)) {
                await model.refresh()
                settings = await session.journalSettings(of: path)
            }
            .onAppear {
                guard timeline == nil else { return }
                let made = JournalTimelineModel(session: session, journal: path)
                timeline = made
                showing = session.beginShowingFile(path)
                Task { await made.refresh() }
            }
            .onDisappear {
                timeline?.stop()
                timeline = nil
                if let showing { session.endShowingFile(showing) }
                showing = nil
                finishDraft()
            }
            // The text of the field is stored encrypted, which needs no key.
            .onChange(of: isClosed) { if isClosed { finishDraft() } }
            .onReceive(
                NotificationCenter.default.publisher(for: .NSCalendarDayChanged).receive(on: RunLoop.main),
                perform: dayChanged)
    }

    @ViewBuilder private var content: some View {
        if let draft = session.shownJournalDraft(in: path, isClosed: isClosed) {
            JournalEntryForm(
                session: session, draft: draft,
                choosePhotos: { choosePhotos { files in Task { await session.addPhotos(files, to: draft) } } },
                dayPicker: dayPicker, recordsPlace: settings?.recordPlace == true
            )
            .padding(20)
        } else if isClosed {
            closed
        } else if let journal {
            VStack(alignment: .leading, spacing: 14) {
                header(journal)
                switch timeline?.phase {
                case .shown: if let timeline { JournalTimeline(model: timeline, open: open) }
                case .failed(let error):
                    Text(JournalText.message(error)).font(palette.font(13)).foregroundStyle(palette.dangerText)
                case .loading, .locked, nil: EmptyView()
                }
            }
            .padding(20)
            .environment(\.themePalette, palette)
        } else if model.list == nil {
            // A restored tab comes before the first read.
            ProgressView().frame(maxWidth: .infinity).padding(.top, 120)
        } else {
            ContentUnavailableView {
                Text("This journal is not here any more").font(palette.font(15, .semibold))
            } description: {
                Text("Its folder was moved or deleted, or its settings cannot be read.").font(palette.font(13))
            }
            .foregroundStyle(palette.muted)
        }
    }

    private func open(_ entry: String, inNewTab: Bool) { session.open(entry, inNewTab: inNewTab) }

    private func dayChanged(_: Notification) { timeline?.today = JournalDate(Date()) }

    private func finishDraft() {
        guard let draft = session.journalDraft(in: path) else { return }
        Task { [session] in await session.finishJournalDraft(draft) }
    }

    private func header(_ journal: Journal) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(verbatim: journal.name)
                    .font(palette.font(18, .semibold))
                    .lineLimit(2)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                if journal.isProtected {
                    Button("Lock") {
                        Task { [session, path] in await session.leaveAndCloseJournal(containing: path) }
                    }
                        .buttonStyle(AppButtonStyle(.secondary, palette: palette))
                }
                Button("Settings") { editSettings(path) }
                    .buttonStyle(AppButtonStyle(.secondary, palette: palette))
                Button("New Entry") { session.beginJournalEntry(in: path) }
                    .buttonStyle(AppButtonStyle(.primary, palette: palette))
            }
            Group {
                if journal.isProtected, let settings {
                    lockTime(settings.lockAfter)
                } else if let timeline, timeline.phase == .shown, !journal.isProtected {
                    Text("\(timeline.days.reduce(0) { $0 + $1.entries.count }) entries")
                } else {
                    // The line keeps its height.
                    Text(verbatim: " ")
                }
            }
            .font(palette.font(12))
            .foregroundStyle(palette.muted)
        }
    }

    private func lockTime(_ seconds: Int) -> Text {
        seconds < 60 ? Text("Locks right after you leave it") : Text("Locks \(seconds / 60) minutes after you leave it")
    }

    private var closed: some View {
        VStack(spacing: 4) {
            Group {
                Text("\(VaultPath.name(of: path)) is locked")
                    .font(palette.font(17, .semibold))
                    .accessibilityAddTraits(.isHeader)
                Text("The entries are encrypted on the disk. AI does not read them.")
                    .font(palette.font(12))
                    .foregroundStyle(palette.muted)
            }
            // Not on the panel: its fields start at the left.
            .multilineTextAlignment(.center)
            unlock.frame(maxWidth: 260).padding(.top, 12)
        }
        .padding(.top, 90)
        .padding(.horizontal, 20)
        .frame(maxWidth: .infinity)
    }
}

private struct JournalPageKey: Equatable {
    let list: JournalListKey
    let isEditingSettings: Bool
}
#endif
