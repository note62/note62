import SharedUI
import SwiftUI
import VaultKit

/// New Journal and the settings of a journal (ADR 0015), the same form.
private struct JournalSettingsSheet: View {
    let session: VaultSession
    @Bindable var model: JournalSettingsModel
    let finish: (JournalSettingsModel.Outcome) -> Void
    /// The dialog that protects the folder of an existing journal or removes the protection.
    @State private var lockFlow: LockFlow?
    @FocusState private var nameFocused: Bool
    @Environment(\.dismiss) private var dismiss
    @Environment(\.themePalette) private var palette

    private var isProtected: Bool { model.isProtected(in: session) }

    /// The protection of an existing journal can be removed only while the notes are unlocked.
    private var cannotUnprotect: Bool {
        model.path != nil && isProtected && session.locks.state != .unlocked
    }

    /// Of an existing journal the switch only opens the dialog of the protection and shows what came of it.
    private var protection: Binding<Bool> {
        Binding(
            get: { isProtected },
            set: { on in
                guard let path = model.path else {
                    model.protects = on
                    return
                }
                lockFlow = on ? .lock(path: path, isFolder: true) : .unlockForGood(path: path, isFolder: true)
            })
    }

    var body: some View {
        NavigationStack {
            Form {
                name
                privacy
                Section("New Entry") {
                    // Without them in this build the switch would do nothing; its value stays as it is.
                    if JournalSuggestions.isAvailable {
                        Toggle("Offer photos and places of the day", isOn: $model.suggestions)
                    }
                    Toggle("Record the place", isOn: $model.recordPlace)
                }
                if !isProtected { agents }
            }
            .disabled(model.isWorking)
            .flatForm()
            .navigationTitle(model.path == nil ? "New Journal" : "Journal Settings")
            .flatBar()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                FlatToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { dismiss() }.disabled(model.isWorking)
                }
                FlatToolbarItem(placement: .confirmationAction) {
                    Button(model.path == nil ? "Create" : "Save", action: submit).disabled(!model.canSubmit)
                }
            }
        }
        .flatSheet()
        .interactiveDismissDisabled(model.isWorking)
        .sheet(item: $lockFlow) { flow in
            LockFlowSheet(session: session, flow: flow) { lockFlow = nil }
        }
        .onAppear { if model.path == nil { nameFocused = true } }
    }

    private var name: some View {
        Section {
            TextField("Name", text: $model.name)
                .focused($nameFocused)
                .submitLabel(.done)
        } footer: {
            if let error = model.problem(in: session) {
                Label(JournalText.message(error), icon: .alert).foregroundStyle(palette.danger)
            } else if model.path == nil {
                Text("A folder of the same name is created in “\(session.newJournalsFolder)”.")
            } else {
                Text("The folder of the journal has the same name.")
            }
        }
    }

    private var privacy: some View {
        Section {
            Toggle("Protect with a password and Face ID", isOn: protection)
                .disabled(cannotUnprotect || model.isProtectedByFolder(in: session))
            if isProtected {
                Picker("Lock", selection: $model.lockAfter) {
                    ForEach(JournalSettings.lockChoices, id: \.self) { Text(Self.lockTitle($0)).tag($0) }
                }
            }
        } header: {
            Text("Privacy")
        } footer: {
            if cannotUnprotect { Text("Unlock the notes first to remove the protection.") }
            if model.isProtectedByFolder(in: session) {
                Text("“\(session.newJournalsFolder)” is protected, so the journal is too.")
            }
        }
    }

    private var agents: some View {
        Section {
            Toggle("Agents may read this journal", isOn: $model.agents)
        } footer: {
            Text(
                """
                Note62 cannot stop a program that runs with your rights on a Mac from reading the files. \
                Protect the journal with a password if nobody else may read it.
                """)
        }
    }

    private static func lockTitle(_ seconds: Int) -> LocalizedStringKey {
        switch seconds {
        case 0: "Right after leaving it"
        case 60: "After 1 minute"
        default: "After \(seconds / 60) minutes"
        }
    }

    private func submit() {
        Task {
            guard let outcome = await model.submit() else { return }
            finish(outcome)
            dismiss()
        }
    }
}

/// The settings of a journal with the dialogs that can follow them: the protection of a new journal, and the links that
/// a new name changes.
private struct JournalSettingsDialogs: ViewModifier {
    @Binding var settings: JournalSettingsModel?
    let session: VaultSession
    /// The path the journal had (`nil` for a new one) and the one it has now.
    let changed: (String?, String) -> Void
    /// What follows once the sheet on screen is gone.
    @State private var next: Next?
    @State private var lockFlow: LockFlow?
    @State private var refactor: RefactorModel?

    private enum Next {
        case protect(String)
        case rename(RefactorModel)
        case unlock
        /// The last step: the view below may go with it (the column of the iPad in portrait), and its sheets too.
        case tell(old: String?, new: String)
    }

    func body(content: Content) -> some View {
        content
            .sheet(item: $settings, onDismiss: showNext) { model in
                JournalSettingsSheet(session: session, model: model) { finish($0, of: model) }
                    .onPagePalette()
            }
            .sheet(item: $lockFlow, onDismiss: showNext) { flow in
                LockFlowSheet(session: session, flow: flow) { lockFlow = nil }
                    .onPagePalette()
            }
            .sheet(item: $refactor, onDismiss: showNext) { model in
                RefactorSheet(session: session, model: model, onUnlock: { next = .unlock }, onClose: { close(model) })
                    .onPagePalette()
            }
    }

    private func finish(_ outcome: JournalSettingsModel.Outcome, of model: JournalSettingsModel) {
        switch outcome {
        case .created(let path, protect: true): next = .protect(path)
        case .created(let path, protect: false): next = .tell(old: nil, new: path)
        case .saved(let path): next = .tell(old: model.path, new: path)
        case .rename(let refactor): next = .rename(refactor)
        }
    }

    private func showNext() {
        let step = next
        next = nil
        switch step {
        case .protect(let path):
            next = .tell(old: nil, new: path)
            lockFlow = .lock(path: path, isFolder: true)
        case .rename(let model): refactor = model
        case .unlock: lockFlow = .unlockAll
        case .tell(let old, let new): changed(old, new)
        case nil: break
        }
    }

    private func close(_ model: RefactorModel) {
        if case .done(let outcome) = model.phase { next = .tell(old: model.path, new: outcome.destination) }
        refactor = nil
    }
}

/// Says that a renamed or moved journal has lost its settings and is an ordinary folder now.
private struct UnmarkedJournalsAlert: ViewModifier {
    let session: VaultSession

    func body(content: Content) -> some View {
        content.alert(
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
}

extension View {
    /// The sheet with the settings of a journal while `settings` is set, and the dialogs that follow it.
    func journalSettings(
        _ settings: Binding<JournalSettingsModel?>, session: VaultSession,
        changed: @escaping (_ old: String?, _ new: String) -> Void
    ) -> some View {
        modifier(JournalSettingsDialogs(settings: settings, session: session, changed: changed))
    }

    func unmarkedJournalsAlert(_ session: VaultSession) -> some View {
        modifier(UnmarkedJournalsAlert(session: session))
    }
}
