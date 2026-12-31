#if os(macOS)
import IconKit
import IconKitUI
import SwiftUI
import ThemeKit
import VaultKit

/// New Journal and the settings of a journal on the Mac (ADR 0015): the title, the rows and the buttons, without a
/// background or a size of its own.
public struct JournalForm: View {
    private let session: VaultSession
    @Bindable private var model: JournalSettingsModel
    private let changeProtection: (LockFlow) -> Void
    private let finish: (JournalSettingsModel.Outcome) -> Void
    private let cancel: () -> Void
    @FocusState private var nameFocused: Bool
    @Environment(\.themePalette) private var palette

    /// - Parameters:
    ///   - changeProtection: opens the dialog that protects the folder of an existing journal or removes the protection.
    ///   - finish: what follows after the journal was made or saved.
    public init(
        session: VaultSession, model: JournalSettingsModel, changeProtection: @escaping (LockFlow) -> Void,
        finish: @escaping (JournalSettingsModel.Outcome) -> Void, cancel: @escaping () -> Void
    ) {
        self.session = session
        self.model = model
        self.changeProtection = changeProtection
        self.finish = finish
        self.cancel = cancel
    }

    private var isProtected: Bool { model.isProtected(in: session) }

    private var protection: Binding<Bool> {
        Binding(
            get: { isProtected },
            set: { if let flow = model.setProtection($0) { changeProtection(flow) } })
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(model.path == nil ? "New Journal" : "Journal Settings")
                .font(palette.font(14, .semibold))
                .accessibilityAddTraits(.isHeader)
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 14, verticalSpacing: 12) {
                rows
            }
            .disabled(model.isWorking)
            if let error = model.problem(in: session) {
                Label(JournalText.message(error), icon: .alert)
                    .foregroundStyle(palette.dangerText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            buttons
        }
        .font(palette.font(12))
        .foregroundStyle(palette.text)
        .tint(palette.accent)
        .onAppear { if model.path == nil { nameFocused = true } }
    }

    @ViewBuilder private var rows: some View {
        row("Name") {
            TextField("Name", text: $model.name)
                .labelsHidden()
                .textFieldStyle(.plain)
                .focused($nameFocused)
                .onSubmit(submit)
                .padding(.horizontal, 7)
                .frame(maxWidth: .infinity, minHeight: AppButtonStyle.height)
                .background(RoundedRectangle(cornerRadius: AppButtonStyle.radius).fill(palette.field.fill))
                .overlay(RoundedRectangle(cornerRadius: AppButtonStyle.radius).strokeBorder(palette.field.border))
            if model.path != nil {
                note("The folder of the journal has the same name.")
            } else if session.newJournalsProblem == nil {
                note("A folder of the same name is created in “\(session.newJournalsFolder)”.")
            }
        }
        row("Privacy") {
            Toggle("Protect with a password", isOn: protection)
                .toggleStyle(.checkbox)
                .disabled(model.cannotUnprotect(in: session) || model.isProtectedByFolder(in: session))
            if model.isProtectedByFolder(in: session) {
                note("“\(session.newJournalsFolder)” is protected, so the journal is too.")
            }
            if model.cannotUnprotect(in: session) { note("Unlock the notes first to remove the protection.") }
        }
        if isProtected {
            row("Lock") {
                SegmentedChoice(
                    options: JournalSettings.lockChoices.map { ($0, Text(Self.lockTitle($0))) },
                    selection: $model.lockAfter, palette: palette)
            }
        }
        if isProtected, model.path != nil {
            row("Shortcuts") {
                Toggle("Offer this journal by name", isOn: $model.shortcuts).toggleStyle(.checkbox)
                note(
                    "Shortcuts on this Mac can then add entries to it. The journal stays locked and nothing in it is read."
                )
            }
        }
        row("New Entry") {
            Toggle("Offer photos and places of the day", isOn: $model.suggestions).toggleStyle(.checkbox)
            note("The iPhone offers them when you write a new entry.")
            Toggle("Record the place", isOn: $model.recordPlace).toggleStyle(.checkbox).padding(.top, 4)
        }
        if !isProtected {
            row("Agents") {
                Toggle("Agents may read this journal", isOn: $model.agents).toggleStyle(.checkbox)
                note(
                    """
                    Note62 cannot stop a program that runs with your rights on a Mac from reading the files. \
                    Protect the journal with a password if nobody else may read it.
                    """)
            }
        }
    }

    private func row(_ title: LocalizedStringKey, @ViewBuilder content: () -> some View) -> some View {
        GridRow {
            Text(title).foregroundStyle(palette.muted)
            VStack(alignment: .leading, spacing: 4, content: content)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func note(_ text: LocalizedStringKey) -> some View {
        Text(text)
            .font(palette.font(11))
            .foregroundStyle(palette.muted)
            .fixedSize(horizontal: false, vertical: true)
    }

    private static func lockTitle(_ seconds: Int) -> LocalizedStringKey {
        switch seconds {
        case 0: "Right after leaving it"
        case 60: "After 1 minute"
        default: "After \(seconds / 60) minutes"
        }
    }

    private var buttons: some View {
        HStack {
            Spacer()
            Button("Cancel", role: .cancel, action: cancel)
                .keyboardShortcut(.cancelAction)
                .buttonStyle(AppButtonStyle(.secondary, palette: palette))
                .disabled(model.isWorking)
            Button(model.path == nil ? "Create" : "Save", action: submit)
                .keyboardShortcut(.defaultAction)
                .buttonStyle(AppButtonStyle(.primary, palette: palette))
                .disabled(!model.canSubmit)
        }
    }

    private func submit() {
        Task {
            if let outcome = await model.submit() { finish(outcome) }
        }
    }
}
#endif
