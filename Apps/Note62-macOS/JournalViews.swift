import AppKit
import SharedUI
import SwiftUI
import TasksKit
import UniformTypeIdentifiers
import VaultKit

extension EnvironmentValues {
    /// The sheet of the window with a new journal or the settings of one.
    @Entry var journalSettingsBinding: Binding<JournalSettingsModel?>?
}

/// The "Journals" section of the sidebar (docs/09).
struct JournalsSection: View {
    let session: VaultSession
    @State private var model: JournalsModel
    @Environment(\.chrome) private var chrome
    @Environment(\.journalSettingsBinding) private var settings

    init(session: VaultSession) {
        self.session = session
        _model = State(initialValue: JournalsModel(session: session))
    }

    var body: some View {
        JournalSidebarList(session: session, model: model) {
            settings?.wrappedValue = JournalSettingsModel(session: session)
        } editSettings: {
            editJournal($0, in: session, settings)
        }
        .environment(\.themePalette, chrome)
    }
}

/// The page of a journal in the middle column.
struct JournalDetail: View {
    let session: VaultSession
    let path: String
    @State private var model: JournalsModel
    @Environment(\.journalSettingsBinding) private var settings

    init(session: VaultSession, path: String) {
        self.session = session
        self.path = path
        _model = State(initialValue: JournalsModel(session: session))
    }

    var body: some View {
        JournalPage(
            session: session, path: path, model: model, isEditingSettings: settings?.wrappedValue != nil,
            editSettings: { editJournal($0, in: session, settings) }, choosePhotos: Self.choosePhotos,
            dayPicker: Self.dayPicker, unlock: { UnlockPanel(session: session, path: path) })
    }

    private static func choosePhotos(_ use: @escaping ([URL]) -> Void) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.image]
        panel.message = String(localized: "Choose the photos for the entry")
        panel.begin { response in
            let files = panel.urls
            guard response == .OK, !files.isEmpty else { return }
            Task { @MainActor in use(files) }
        }
    }

    private static func dayPicker(_ day: JournalDate, _ use: @escaping (JournalDate) -> Void) -> AnyView {
        AnyView(
            PropertyDatePopover(date: TaskDate(year: day.year, month: day.month, day: day.day)) { picked in
                JournalDate(year: picked.year, month: picked.month, day: picked.day).map(use)
            }
            .solidPopover())
    }
}

/// Opens the settings as they are on the disk now. A journal that has none any more leaves the list by itself.
@MainActor
private func editJournal(_ path: String, in session: VaultSession, _ settings: Binding<JournalSettingsModel?>?) {
    Task {
        guard let read = await session.journalSettings(of: path) else { return }
        settings?.wrappedValue = JournalSettingsModel(session: session, settings: read)
    }
}

/// The form in a sheet, with the dialog of the protection over it.
private struct JournalSheet: View {
    let session: VaultSession
    let model: JournalSettingsModel
    let finish: (JournalSettingsModel.Outcome) -> Void
    @State private var lockFlow: LockFlow?
    @Environment(\.chrome) private var chrome
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        JournalForm(
            session: session, model: model, changeProtection: { lockFlow = $0 },
            finish: { outcome in
                finish(outcome)
                dismiss()
            }, cancel: { dismiss() }
        )
        .padding(20)
        .frame(width: 500)
        .background(chrome.chrome)
        .environment(\.themePalette, chrome)
        .interactiveDismissDisabled(model.isWorking)
        .lockDialogs(session: session, flow: $lockFlow)
    }
}

private struct JournalDialogs: ViewModifier {
    let session: VaultSession
    @State private var settings: JournalSettingsModel?
    @Binding var refactor: RefactorModel?
    @Binding var lockFlow: LockFlow?
    /// What the sheet ended with: the next dialog opens once the sheet is gone.
    @State private var outcome: JournalSettingsModel.Outcome?

    func body(content: Content) -> some View {
        content
            .environment(\.journalSettingsBinding, $settings)
            .sheet(item: $settings, onDismiss: goOn) { model in
                JournalSheet(session: session, model: model) { outcome = $0 }.solidPopover()
            }
            .alert(
                "A journal lost its settings",
                isPresented: Binding(
                    get: { !session.unmarkedJournals.isEmpty }, set: { if !$0 { session.unmarkedJournals = [] } })
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(
                    """
                    The settings could not be moved with the folder, so it is an ordinary folder now and agents may read \
                    it unless it is protected: \(session.unmarkedJournals.formatted(.list(type: .and)))
                    """)
            }
    }

    private func goOn() {
        defer { outcome = nil }
        switch outcome {
        case .created(let path, let protect):
            session.showJournal(atPath: path)
            if protect { lockFlow = .lock(path: path, isFolder: true) }
        case .rename(let model): refactor = model
        // The page of a renamed journal has followed the folder.
        case .saved, nil: break
        }
    }
}

extension View {
    /// The sheet of a new journal and of the settings of one, the dialogs that follow it, and the word about a journal
    /// that lost its settings.
    func journalDialogs(
        session: VaultSession, refactor: Binding<RefactorModel?>, lockFlow: Binding<LockFlow?>
    ) -> some View {
        modifier(JournalDialogs(session: session, refactor: refactor, lockFlow: lockFlow))
    }
}
