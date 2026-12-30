import IndexKit
import SharedUI
import SwiftUI
import VaultKit

// Renaming and moving with the links fixed (docs/02, docs/09), on the phone and the tablet: a sheet with the name or
// the folder, then what changes, then the confirmation. The model is the one of the Mac (`RefactorModel`).

struct RefactorSheet: View {
    let session: VaultSession
    let model: RefactorModel
    /// Asks for the unlocking of the notes; the caller shows it once this sheet is closed.
    let onUnlock: () -> Void
    let onClose: () -> Void
    @FocusState private var nameFocused: Bool
    @Environment(\.themePalette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title)
                .font(.headline)
                .foregroundStyle(palette.text)
                .accessibilityAddTraits(.isHeader)
            content
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(palette.background)
        .presentationDetents([.medium, .large])
        .flatSheet()
        // While the files change the dialog stays.
        .interactiveDismissDisabled(model.phase == .planning || model.phase == .applying)
        .task { await model.startIfAutomatic() }
        .onChange(of: model.phase) { if case .done = model.phase { onClose() } }
    }

    private var title: LocalizedStringKey {
        switch model.kind {
        case .rename: "Rename “\(model.displayName)”"
        case .move: model.isArchive ? "Archive “\(model.displayName)”" : "Move “\(model.displayName)”"
        }
    }

    private var actionTitle: LocalizedStringKey {
        if model.isArchive { return "Move to Archive" }
        return model.kind == .rename ? "Rename" : "Move"
    }

    @ViewBuilder private var content: some View {
        switch model.phase {
        case .input: input
        case .planning, .applying:
            HStack(spacing: 10) {
                ProgressView()
                Text(model.phase == .planning ? "Looking for links…" : "Changing links…")
                    .foregroundStyle(palette.muted)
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
                .focused($nameFocused)
                .submitLabel(.done)
                .onSubmit(submit)
                .onAppear { nameFocused = true }
                .foregroundStyle(palette.text)
                .padding(.horizontal, 12)
                .frame(minHeight: 44)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(palette.border))
        } else {
            folderList
        }
        buttons(confirm: submit, enabled: model.canSubmit)
    }

    private func submit() {
        guard model.canSubmit else { return }
        Task { await model.submit() }
    }

    private func buttons(confirm: @escaping () -> Void, enabled: Bool, back: Bool = false) -> some View {
        HStack(spacing: 8) {
            if back { ActionButton(title: "Back") { model.back() } }
            Spacer()
            ActionButton(title: "Cancel", action: onClose)
            ActionButton(title: actionTitle, kind: .primary, action: confirm)
                .disabled(!enabled)
        }
    }

    /// The folders of the vault, as a tree: the vault itself first, the folder that is moved (and what is in it) is
    /// not offered.
    private var folderList: some View {
        let folders = session.allFolders.filter { !VaultPath.isDescendant($0, of: model.path) }
        return ScrollView {
            LazyVStack(spacing: 0) {
                folderRow(path: "", name: session.vault.name, depth: 0)
                ForEach(folders, id: \.self) { path in
                    folderRow(path: path, name: VaultPath.name(of: path), depth: VaultPath.components(path).count)
                }
            }
        }
        .accessibilityLabel(Text("Into folder"))
    }

    private func folderRow(path: String, name: String, depth: Int) -> some View {
        let chosen = VaultPath.normalized(model.destinationFolder) == VaultPath.normalized(path)
        let current = VaultPath.normalized(VaultPath.parent(of: model.path)) == VaultPath.normalized(path)
        return Button {
            model.destinationFolder = path
        } label: {
            HStack(spacing: 8) {
                Color.clear.frame(width: CGFloat(depth) * 16, height: 1)
                AppIconView(path.isEmpty ? .inbox : session.folderIcon(atPath: path))
                    .foregroundStyle(chosen ? palette.accentText : palette.muted)
                    .iconColumn()
                Text(verbatim: name).lineLimitForTextSize()
                Spacer(minLength: 4)
                if current {
                    Text("Here").font(.footnote).foregroundStyle(palette.muted)
                }
                if chosen {
                    AppIconView(.check).foregroundStyle(palette.accentText)
                }
            }
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(chosen ? palette.accentText : palette.text)
        .background(RowBackground(selected: chosen))
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }

    // MARK: Preview

    private func previewContent(_ preview: RefactorPreview) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(RefactorText.summary(preview)).foregroundStyle(palette.text)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(preview.plan.edits, id: \.path) { edit in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: edit.path).fontWeight(.medium).lineLimitForTextSize()
                            Text("Links: \(edit.rewrites.count)")
                                .font(.caption)
                                .foregroundStyle(palette.muted)
                            if let first = preview.shownRewrite(of: edit) {
                                Text(verbatim: "\(first.before) → \(first.after)")
                                    .font(.caption.monospaced())
                                    .foregroundStyle(palette.muted)
                                    .lineLimitForTextSize()
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityElement(children: .combine)
                    }
                    ForEach(Array(preview.plan.warnings.enumerated()), id: \.offset) { _, warning in
                        Label(RefactorText.warning(warning), icon: .alert)
                            .font(.callout)
                            .foregroundStyle(palette.danger)
                    }
                    if preview.lockedNoteCount > 0 {
                        Label(
                            "Links in locked notes are not changed (they are never decrypted for this) and may stop working.",
                            icon: .lock
                        )
                        .font(.callout)
                        .foregroundStyle(palette.muted)
                    }
                }
            }
            buttons(confirm: { Task { await model.confirm() } }, enabled: true, back: model.hasInputStep)
        }
    }

    // MARK: Failure

    private func failure(_ error: RefactorError) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(RefactorText.message(error), icon: .alert)
                .foregroundStyle(palette.danger)
            HStack(spacing: 8) {
                Spacer()
                ActionButton(title: "Close", action: onClose)
                if model.hasInputStep { ActionButton(title: "Back") { model.back() } }
                // The notes locked meanwhile (the key left the memory): the unlocking is offered, as on the Mac.
                if error == .lockedNote {
                    ActionButton(title: "Unlock…", kind: .primary) {
                        onUnlock()
                        onClose()
                    }
                }
            }
        }
    }
}
