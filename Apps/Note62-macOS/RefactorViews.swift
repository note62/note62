import IndexKit
import SharedUI
import SwiftUI
import UniformTypeIdentifiers
import VaultKit

// Renaming and moving with the links fixed (docs/02, docs/09): the dialog with the preview of what changes, the bar
// that takes it back, and the item that is dragged in the tree.

/// An item of the tree dragged to another folder.
struct DraggedItem: Codable, Transferable {
    let path: String

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .json)
    }
}

/// Texts of the failures of a rename or a move.
enum RefactorText {
    static func message(_ error: RefactorError) -> String {
        switch error {
        case .indexUnavailable:
            String(localized: "The links to this item are not known yet. Wait until the vault is indexed.")
        case .invalidName: String(localized: "The name cannot be used as a file name.")
        case .unsavedConflict: String(localized: "Settle the conflict with the file on disk first.")
        case .lockedNote: String(localized: "Locked notes cannot be renamed or moved.")
        case .protectedAttachment:
            String(
                localized:
                    "Protected attachments, and folders that hold them, cannot be renamed or moved yet: the links to them would break."
            )
        case .noteBeingLocked: String(localized: "The note is being locked, so nothing was written.")
        case .refactor(let failure): message(failure)
        case .other(let message): message
        }
    }

    private static func message(_ error: LinkRefactorError) -> String {
        switch error {
        case .notFound(let path): String(localized: "“\(path)” no longer exists.")
        case .destinationExists(let path): String(localized: "“\(path)” exists already. Nothing was replaced.")
        case .invalidDestination: String(localized: "The new name or place cannot be used.")
        case .movedIntoItself: String(localized: "A folder cannot be moved into itself.")
        case .planChanged(let path):
            String(localized: "“\(path)” changed since the preview. Try again.")
        case .rewriteFailed(let path, _): String(localized: "A link in “\(path)” could not be rewritten.")
        case .failed(let path, _, let rolledBack):
            if rolledBack {
                String(localized: "“\(path)” could not be changed. Everything was put back as it was.")
            } else {
                String(localized: "“\(path)” could not be changed, and putting everything back failed.")
            }
        }
    }

    static func warning(_ warning: LinkWarning) -> String {
        switch warning.kind {
        case .cannotKeepLink: String(localized: "A link in “\(warning.path)” cannot be kept pointing to the same file.")
        case .attachmentNotMoved: String(localized: "The attachment “\(warning.path)” stays where it is.")
        case .unreadableNote: String(localized: "“\(warning.path)” cannot be read, so its links are not fixed.")
        }
    }

    static func summary(_ preview: RefactorPreview) -> String {
        if preview.changedNoteCount == 0 { return String(localized: "No other note has to change.") }
        return String(
            localized: "Links to rewrite: \(preview.rewrittenLinkCount), in notes: \(preview.changedNoteCount).")
    }

    static func done(_ outcome: RefactorOutcome) -> String {
        var name = VaultPath.name(of: outcome.destination)
        if name.lowercased().hasSuffix(".md") { name.removeLast(3) }
        switch outcome.request {
        case .rename: return String(localized: "Renamed to “\(name)”.")
        case .move: return String(localized: "Moved “\(name)”.")
        }
    }
}

/// The dialog of a rename or a move: the name or the folder, then what changes, then the confirmation.
struct RefactorSheet: View {
    let session: VaultSession
    let model: RefactorModel
    let onClose: () -> Void
    @FocusState private var nameFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.headline)
            content
        }
        .padding(20)
        .frame(width: 460)
        .task {
            // A drop has chosen the folder already: the plan is made at once.
            if model.autoSubmit, model.phase == .input { await model.submit() }
        }
        .onChange(of: model.phase) { if case .done = model.phase { onClose() } }
    }

    private var title: String {
        switch model.kind {
        case .rename: String(localized: "Rename “\(model.displayName)”")
        case .move: String(localized: "Move “\(model.displayName)”")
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
            Picker("Into folder", selection: $model.destinationFolder) {
                Text(session.vault.name).tag("")
                ForEach(session.allFolders.filter { !VaultPath.isDescendant($0, of: model.path) }, id: \.self) {
                    Text($0).tag($0)
                }
            }
        }
        HStack {
            Spacer()
            Button("Cancel", role: .cancel, action: onClose).keyboardShortcut(.cancelAction)
            Button(model.kind == .rename ? "Rename" : "Move", action: submit)
                .keyboardShortcut(.defaultAction)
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
                        if let first = edit.rewrites.first {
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
                Label(RefactorText.warning(warning), systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.orange)
            }
            if preview.lockedNoteCount > 0 {
                Label(
                    "Links in locked notes are not changed (they are never decrypted for this) and may stop working.",
                    systemImage: "lock"
                )
                .font(.callout)
                .foregroundStyle(.secondary)
            }
            HStack {
                Button("Back") { model.back() }
                Spacer()
                Button("Cancel", role: .cancel, action: onClose).keyboardShortcut(.cancelAction)
                Button(model.kind == .rename ? "Rename" : "Move") { Task { await model.confirm() } }
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    private func failure(_ error: RefactorError) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(RefactorText.message(error), systemImage: "exclamationmark.triangle")
                .foregroundStyle(.red)
            HStack {
                Spacer()
                Button("Close", role: .cancel, action: onClose).keyboardShortcut(.cancelAction)
                Button("Back") { model.back() }.keyboardShortcut(.defaultAction)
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
        if let outcome = session.lastRefactor {
            HStack(spacing: 10) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                VStack(alignment: .leading, spacing: 1) {
                    Text(RefactorText.done(outcome)).lineLimit(1)
                    Text(detail(outcome)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                Button("Undo") { undo() }
                    .disabled(session.openNote?.isDirty == true)
                    .help("Put everything back (⌘Z in the sidebar)")
                Button {
                    session.dismissLastRefactor()
                } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(chrome.chrome, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(chrome.border))
            .shadow(color: .black.opacity(0.12), radius: 8, y: 2)
            .padding(10)
            .alert(
                "The change could not be taken back",
                isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })
            ) {
                Button("OK") {}
            } message: {
                Text(failure ?? "")
            }
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    private func detail(_ outcome: RefactorOutcome) -> String {
        if outcome.changedNoteCount == 0 { return String(localized: "No other note changed.") }
        return String(localized: "Links fixed: \(outcome.rewrittenLinkCount), in notes: \(outcome.changedNoteCount).")
    }

    private func undo() {
        Task {
            do { try await session.undoLastRefactor() } catch {
                failure = RefactorText.message((error as? RefactorError) ?? .other(error.localizedDescription))
            }
        }
    }
}
