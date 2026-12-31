import IndexKit
import SharedUI
import SwiftUI
import ThemeKit
import VaultKit

// Renaming and moving with the links fixed (docs/02, docs/09): the dialog with the preview of what changes, the bar
// that takes it back. The item that is dragged in the tree is `DraggedItem` (SharedUI).

/// Shows the dialog of a rename or a move; when it asked to unlock the notes, the unlocking follows once it is gone.
private struct RefactorSheetHost: ViewModifier {
    let session: VaultSession
    @Binding var model: RefactorModel?
    @Binding var lockFlow: LockFlow?
    @State private var unlocksAfter = false

    func body(content: Content) -> some View {
        content.sheet(item: $model, onDismiss: unlockIfAsked) { item in
            RefactorSheet(session: session, model: item, onUnlock: { unlocksAfter = true }, onClose: { model = nil })
                .solidPopover()
        }
    }

    private func unlockIfAsked() {
        guard unlocksAfter else { return }
        unlocksAfter = false
        lockFlow = .unlockAll
    }
}

extension View {
    func refactorSheet(
        session: VaultSession, model: Binding<RefactorModel?>, lockFlow: Binding<LockFlow?>
    ) -> some View {
        modifier(RefactorSheetHost(session: session, model: model, lockFlow: lockFlow))
    }
}

/// The dialog of a rename or a move: the name or the folder, then what changes, then the confirmation.
struct RefactorSheet: View {
    let session: VaultSession
    let model: RefactorModel
    let onUnlock: () -> Void
    let onClose: () -> Void
    @Environment(\.chrome) private var chrome
    @FocusState private var nameFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.headline)
            content
        }
        .padding(20)
        .frame(width: 460)
        .task {
            // A drop or the archive has chosen the folder already: the plan is made at once.
            await model.startIfAutomatic()
        }
        .onChange(of: model.phase) { if case .done = model.phase { onClose() } }
    }

    private var confirmTitle: LocalizedStringKey {
        if model.isArchive { return "Move to Archive" }
        return model.kind == .rename ? "Rename" : "Move"
    }

    private var title: String {
        switch model.kind {
        case .rename: String(localized: "Rename “\(model.displayName)”")
        case .move:
            if model.isArchive {
                String(localized: "Archive “\(model.displayName)”")
            } else {
                String(localized: "Move “\(model.displayName)”")
            }
        }
    }

    @ViewBuilder private var content: some View {
        switch model.phase {
        case .input: input
        case .planning, .applying:
            HStack {
                ProgressView().controlSize(.small)
                Text(model.phase == .planning ? "Looking for links…" : "Changing links…")
            }
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.vertical, 12)
        case .preview(let preview): previewContent(preview)
        case .failed(let error): failure(error)
        case .done: EmptyView()
        }
    }

    // MARK: Input

    @ViewBuilder private var input: some View {
        if model.kind == .rename {
            @Bindable var model = model
            TextField("New name", text: $model.name)
                .textFieldStyle(.roundedBorder)
                .focused($nameFocused)
                .onSubmit(submit)
                .onAppear { nameFocused = true }
        } else {
            @Bindable var model = model
            LabeledContent("Into folder") {
                AppPopup(
                    options: [("", Text(verbatim: session.vault.name))]
                        + session.allFolders.filter { !VaultPath.isDescendant($0, of: model.path) }
                        .map { ($0, Text(verbatim: $0)) },
                    selection: $model.destinationFolder)
            }
        }
        HStack {
            Spacer()
            Button("Cancel", role: .cancel, action: onClose).keyboardShortcut(.cancelAction)
                .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
            Button(model.kind == .rename ? "Rename" : "Move", action: submit)
                .keyboardShortcut(.defaultAction)
                .buttonStyle(AppButtonStyle(.primary, palette: chrome))
                .disabled(!model.canSubmit)
        }
    }

    private func submit() {
        guard model.canSubmit else { return }
        Task { await model.submit() }
    }

    // MARK: Preview

    private func previewContent(_ preview: RefactorPreview) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(RefactorText.summary(preview))
            if !preview.plan.edits.isEmpty {
                List(preview.plan.edits, id: \.path) { edit in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(edit.path).fontWeight(.medium).lineLimit(1)
                        Text("Links: \(edit.rewrites.count)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if let first = preview.shownRewrite(of: edit) {
                            Text("\(first.before) → \(first.after)")
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }
                .frame(height: min(CGFloat(preview.plan.edits.count) * 52 + 12, 220))
            }
            ForEach(Array(preview.plan.warnings.enumerated()), id: \.offset) { _, warning in
                Label(RefactorText.warning(warning), icon: .alert)
                    .font(.callout)
                    .foregroundStyle(.stateWarning)
            }
            if preview.lockedNoteCount > 0 {
                Label(
                    "Links in locked notes are not changed (they are never decrypted for this) and may stop working.",
                    icon: .lock
                )
                .font(.callout)
                .foregroundStyle(.secondary)
            }
            HStack {
                if model.hasInputStep {
                    Button("Back") { model.back() }
                        .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
                }
                Spacer()
                Button("Cancel", role: .cancel, action: onClose).keyboardShortcut(.cancelAction)
                    .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
                Button(confirmTitle) { Task { await model.confirm() } }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(AppButtonStyle(.primary, palette: chrome))
            }
        }
    }

    private func failure(_ error: RefactorError) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(RefactorText.message(error), icon: .alert)
                .foregroundStyle(.stateDanger)
            HStack {
                Spacer()
                Button("Close", role: .cancel, action: onClose).keyboardShortcut(.cancelAction)
                    .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
                // The notes locked meanwhile (the key left the memory): the unlocking is offered.
                if error == .lockedNote {
                    Button("Unlock…") {
                        // The window shows the unlocking when this sheet has gone.
                        onUnlock()
                        onClose()
                    }
                    .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
                }
                if model.hasInputStep {
                    Button("Back") { model.back() }
                        .keyboardShortcut(.defaultAction)
                        .buttonStyle(AppButtonStyle(.primary, palette: chrome))
                }
            }
        }
    }
}

/// What the last rename or move did, with the way back (⌘Z in the sidebar).
struct RefactorUndoBar: View {
    let session: VaultSession
    @Environment(\.chrome) private var chrome
    @State private var failure: String?

    var body: some View {
        ZStack {
            if let outcome = session.lastRefactor, session.showsRefactorBar { bar(outcome) }
        }
        // Outside the bar: its time may be over while the message is read.
        .alert(
            "The change could not be taken back",
            isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })
        ) {
            Button("OK") {}
        } message: {
            Text(failure ?? "")
        }
    }

    private func bar(_ outcome: RefactorOutcome) -> some View {
        HStack(spacing: 10) {
            AppIconView(.checkCircle).foregroundStyle(.stateSuccess)
            VStack(alignment: .leading, spacing: 1) {
                if session.earlierRefactors.isEmpty {
                    Text(RefactorText.done(outcome)).lineLimit(1)
                    Text(detail(outcome)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                } else {
                    Text(BulkText.moved(session.earlierRefactors.count + 1)).lineLimit(1)
                    Text(batchDetail(outcome)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .holdsUndoBarUnderVoiceOver(session, part: 0)
            .padding(.trailing, 8)
            Button("Undo") { undo() }
                .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
                .disabled(session.openNote?.isDirty == true)
                .help("Put everything back (⌘Z in the sidebar)")
                .holdsUndoBarUnderVoiceOver(session, part: 1)
            AppIconButton(.close, label: "Dismiss") { session.dismissLastRefactor() }
                .holdsUndoBarUnderVoiceOver(session, part: 2)
        }
        .undoToast()
        .holdsUndoBarUnderPointer(session)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    private func detail(_ outcome: RefactorOutcome) -> String {
        if outcome.changedNoteCount == 0 { return String(localized: "No other note changed.") }
        return String(localized: "Links fixed: \(outcome.rewrittenLinkCount), in notes: \(outcome.changedNoteCount).")
    }

    /// The links of the whole step, and the notes they are in (a note that several moves changed counts once).
    private func batchDetail(_ last: RefactorOutcome) -> String {
        let all = session.earlierRefactors + [last]
        let notes = Set(all.flatMap(\.receipt.editedPaths)).count
        if notes == 0 { return String(localized: "No other note changed.") }
        let links = all.reduce(0) { $0 + $1.rewrittenLinkCount }
        return String(localized: "Links fixed: \(links), in notes: \(notes).")
    }

    private func undo() {
        Task {
            do { try await session.undoLastRefactor() } catch {
                failure = RefactorText.message((error as? RefactorError) ?? .other(error.localizedDescription))
            }
        }
    }
}
