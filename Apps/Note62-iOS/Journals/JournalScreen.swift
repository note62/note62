import SharedUI
import SwiftUI
import VaultKit

/// A journal (ADR 0015): its timeline, or the way to unlock it while it is protected and closed.
struct JournalScreen: View {
    let session: VaultSession
    let path: String
    /// Whether the place of the journals is the one on screen; the iPhone keeps the others under it.
    var isActive = true
    /// The page is on screen, and its journal already counts as shown.
    var onShown: () -> Void = {}
    /// Opens the note of an entry.
    let open: (String) -> Void
    /// The journal was renamed (its new path) or is not there any more (`nil`).
    let moved: (String?) -> Void
    @State private var timeline: Timeline?
    @State private var journalSettings: JournalSettings?
    @State private var settings: JournalSettingsModel?
    @State private var draft: JournalEntryDraft?
    @State private var isOnScreen = false
    @State private var showing: UUID?
    /// The journal was open here: when it closes on screen, Face ID waits for a tap instead of opening it again.
    @State private var wasOpen = false
    @Environment(\.themePalette) private var palette

    /// The model lives as long as the screen, also while a note lies over it; then it lets go of everything.
    @MainActor private final class Timeline {
        let model: JournalTimelineModel
        init(_ model: JournalTimelineModel) { self.model = model }
        isolated deinit { model.stop() }
    }

    private static let dayChanged = NotificationCenter.default.publisher(for: .NSCalendarDayChanged)
        .receive(on: RunLoop.main)

    private var model: JournalTimelineModel? { timeline?.model }
    private var isShown: Bool { isOnScreen && isActive }
    private var isProtected: Bool { session.isInLockedFolder(path) }

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(palette.background)
            .navigationTitle(Text(verbatim: VaultPath.name(of: path)))
            .flatBar()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                FlatToolbarItem(placement: .topBarTrailing) {
                    Button("Settings", action: editSettings)
                        .accessibilityLabel(Text("Journal Settings"))
                        .disabled(model == nil || failure != nil)
                }
            }
            .task { await start() }
            .onChange(of: model?.phase) { if model?.phase == .shown { wasOpen = true } }
            .onAppear { isOnScreen = true }
            .onDisappear { isOnScreen = false }
            .onChange(of: isShown, initial: true) { _, shown in keepOpen(shown) }
            .onReceive(Self.dayChanged) { _ in model?.today = JournalDate(.now) }
            .journalSettings($settings, session: session) { _, new in
                if new != path { moved(new) } else { Task { await readSettings() } }
            }
            .sheet(item: $draft) { draft in
                NewEntrySheet(session: session, draft: draft).onDialogPalette()
            }
    }

    @ViewBuilder private var content: some View {
        switch model?.phase {
        case nil, .loading: ProgressView()
        case .locked: ClosedJournal(session: session, path: path, asksAtOnce: isShown && !wasOpen)
        case .failed(let error):
            ContentUnavailableView(
                "The journal cannot be read", icon: .alert, description: Text(verbatim: JournalText.message(error)))
        case .shown:
            if let model { list(model) }
        }
    }

    private var failure: JournalError? {
        if case .failed(let error) = model?.phase { error } else { nil }
    }

    private func list(_ model: JournalTimelineModel) -> some View {
        List {
            header.journalRow(selected: false)
            if let day = model.earlierYears.first, let entry = day.entries.first, let today = model.today {
                EarlierYear(model: model, entry: entry, years: today.year - day.date.year) { open(entry.path) }
                    .journalRow(selected: false)
            }
            ForEach(model.days) { day in
                ForEach(day.entries) { entry in
                    EntryRow(
                        model: model, entry: entry, showsDay: entry.id == day.entries.first?.id,
                        isProtected: isProtected
                    ) { open(entry.path) }
                    .journalRow(selected: false)
                }
            }
            if model.days.isEmpty {
                Text("Nothing here yet. The first entry can be a single sentence.")
                    .foregroundStyle(palette.muted)
                    .padding(.vertical, 8)
                    .journalRow(selected: false)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                ActionButton(title: "New Entry", kind: .primary) { draft = session.journalEntryDraft(in: path) }
                if isProtected {
                    ActionButton(title: "Lock") {
                        Task { await session.leaveAndCloseJournal(containing: path) }
                    }
                }
            }
            if isProtected, let lockAfter = journalSettings?.lockAfter {
                Group {
                    if lockAfter == 0 {
                        Text("Locks right after you leave it")
                    } else {
                        Text("Locks \(lockAfter / 60) minutes after you leave it")
                    }
                }
                .font(.footnote)
                .foregroundStyle(palette.muted)
            }
        }
        .padding(.vertical, 8)
    }

    // MARK: -

    private func start() async {
        await readSettings()
        guard timeline == nil else { return }
        let model = JournalTimelineModel(session: session, journal: path)
        model.pictureLimit = EntryRow.pictureLimit
        model.pictureSize = 400
        timeline = Timeline(model)
        await model.refresh()
    }

    private func readSettings() async {
        journalSettings = await session.journalSettings(of: path)
    }

    /// While the page is on screen the journal does not count as left.
    private func keepOpen(_ shown: Bool) {
        // Who comes back to a journal that closed meanwhile is asked at once again.
        wasOpen = shown && model?.phase == .shown
        if shown, showing == nil {
            showing = session.beginShowingFile(path)
            onShown()
        } else if !shown, let showing {
            session.endShowingFile(showing)
            self.showing = nil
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

/// In place of the timeline of a closed journal: nothing of it, not even its days.
private struct ClosedJournal: View {
    let session: VaultSession
    let path: String
    let asksAtOnce: Bool
    @Environment(\.themePalette) private var palette

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                AppIconView(.lock, size: 48.5).foregroundStyle(palette.muted).accessibilityHidden(true)
                Text("\(VaultPath.name(of: path)) is locked")
                    .font(.title2.weight(.semibold))
                    .multilineTextAlignment(.center)
                Text("The entries are encrypted on the disk. AI does not read them.")
                    .foregroundStyle(palette.muted)
                    .multilineTextAlignment(.center)
                UnlockPanelView(session: session, path: path, asksAtOnce: asksAtOnce)
            }
            .padding(24)
            .frame(maxWidth: 380)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
    }
}
