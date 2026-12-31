import SharedUI
import SwiftUI
import VaultKit

// More notes of the tree at once (docs/09): "Select" in the long press of a note turns on the standard edit mode, with
// pin, move, archive and the trash. The work is the one of the Mac (`VaultSession+BulkItems`).

extension EnvironmentValues {
    @Entry var selectNote: SelectNote?
}

/// Starts the selection with the note picked (the long press of a note on the phone).
struct SelectNote {
    let run: (String) -> Void
}

private struct NoteSelecting: ViewModifier {
    let session: VaultSession
    @State private var confirming: Confirmation?
    @Environment(NotesDialogsModel.self) private var dialogs
    @Environment(\.itemActions) private var actions
    @Environment(AppearanceModel.self) private var appearance
    @Environment(\.themePalette) private var palette
    @ScaledMetric(relativeTo: .body) private var treeHeight = TreeRowMetrics.height

    private enum Confirmation: Identifiable {
        case trash(BulkTrashPlan)
        case archive([String])

        var id: String {
            switch self {
            case .trash: "trash"
            case .archive: "archive"
            }
        }
    }

    /// The picked notes in the order of the tree.
    private var paths: [String] { session.pickedInTree(dialogs.picked) }

    func body(content: Content) -> some View {
        Group {
            if dialogs.isSelecting {
                list
            } else {
                content.environment(\.selectNote, startSelecting)
            }
        }
        .confirmationDialog(
            question, isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
            titleVisibility: .visible, presenting: confirming
        ) { confirmation in
            switch confirmation {
            case .trash(let plan):
                Button("Move to Trash", role: .destructive) { trash(plan.paths) }
            case .archive(let paths):
                Button("Move to Archive") { archive(paths) }
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var startSelecting: SelectNote {
        SelectNote { dialogs.startSelecting(with: $0) }
    }

    private var list: some View {
        @Bindable var dialogs = dialogs
        return List(selection: $dialogs.picked) {
            ForEach(session.rows) { row in
                if row.item.isFolder {
                    folderRow(row)
                } else {
                    pickRow(row.item, depth: row.depth)
                }
            }
        }
        .environment(\.editMode, .constant(.active))
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        // The rows of the tree are as dense here as outside the selection.
        .environment(\.defaultMinListRowHeight, 0)
        .listRowSpacing(0)
        .background(palette.underGradient(palette.background))
        .toolbar {
            FlatToolbarItem(placement: .topBarTrailing) { Button("Done") { dialogs.finishSelecting() } }
            FlatToolbarItemGroup(placement: .bottomBar) { buttons }
        }
        .toolbar(.hidden, for: .tabBar)
    }

    private var folderStyle: TreeFolderStyle { session.folderStyle(appearance.settings) }

    private func pickRow(_ note: TreeItem, depth: Int) -> some View {
        HStack(spacing: 8) {
            TreeIndent(depth: depth)
            AppIconView(session.noteIcon(note.treeIcon, atPath: note.id))
                .foregroundStyle(palette.dimColor(folderStyle.isDimmed(note.id)) ?? palette.muted)
                .iconColumn()
            Text(verbatim: note.displayName).lineLimitForTextSize()
            Spacer(minLength: 0)
        }
        .foregroundStyle(palette.dimColor(folderStyle.isDimmed(note.id)) ?? palette.text)
        .opacity(palette.dimOpacity(folderStyle.isDimmed(note.id)))
        .frame(minHeight: treeHeight)
        .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
        .listRowBackground(palette.underGradient(palette.background))
        .modifier(
            NoteDrag(
                vault: session.vault.id, path: note.id, icon: session.noteIcon(.note, atPath: note.id),
                selection: dialogs.picked.contains(note.id) ? paths : []))
    }

    /// A folder of the tree only opens and closes; it is not picked itself.
    private func folderRow(_ row: TreeRow) -> some View {
        Button {
            session.toggle(row.id)
        } label: {
            HStack(spacing: 4) {
                Color.clear.frame(width: CGFloat(row.depth) * 16, height: 1)
                AppIconView(.chevronRight, size: 14.5)
                    .rotationEffect(.degrees(row.isExpanded ? 90 : 0))
                    .foregroundStyle(palette.faint)
                    .iconColumn(28, icon: 14.5)
                    .opacity(row.isExpandable ? 1 : 0)
                HStack(spacing: 8) {
                    AppIconView(session.noteIcon(of: row.item))
                        .foregroundStyle(palette.dimColor(folderStyle.isDimmed(row.id)) ?? palette.muted)
                        .iconColumn()
                    Text(verbatim: row.item.treeTitle)
                        .fontWeight(folderStyle.isBold(isFolder: true) ? .semibold : .regular)
                        .lineLimitForTextSize()
                }
                Spacer(minLength: 0)
            }
            .frame(minHeight: treeHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(palette.dimColor(folderStyle.isDimmed(row.id)) ?? palette.text)
        .opacity(palette.dimOpacity(folderStyle.isDimmed(row.id)))
        .accessibilityValue(row.isExpanded ? Text("Expanded") : Text("Collapsed"))
        .selectionDisabled()
        .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
        .listRowBackground(palette.underGradient(palette.background))
    }

    @ViewBuilder private var buttons: some View {
        Button("Move…", icon: .folder, action: move).disabled(dialogs.picked.isEmpty)
        Spacer()
        Button("Move to Archive", icon: .archive, action: askArchive).disabled(dialogs.picked.isEmpty)
        Spacer()
        Button("Move to Trash", icon: .trash, action: askTrash)
            .keyboardShortcut(.delete, modifiers: .command)
            .disabled(dialogs.picked.isEmpty)
    }

    private var question: Text {
        switch confirming {
        case .trash(let plan): Text(verbatim: BulkText.trashQuestion(plan.targets.count))
        case .archive(let paths): Text("Move \(paths.count) items to the archive?")
        case nil: Text(verbatim: "")
        }
    }

    // MARK: Actions

    private func move() {
        // One note goes through the dialog of a single move, which shows what changes.
        if paths.count == 1, let path = paths.first {
            actions.move(path)
            dialogs.finishSelecting()
        } else {
            dialogs.moving = session.bulkMoveModel(for: paths)
        }
    }

    private func askTrash() {
        let plan = session.bulkTrashPlan(for: paths)
        if plan.targets.isEmpty {
            dialogs.failure = BulkText.notTrashed(plan.refused)
        } else {
            confirming = .trash(plan)
        }
    }

    private func askArchive() {
        if session.archiveFolder == nil {
            actions.explainArchive()
        } else {
            confirming = .archive(paths)
        }
    }

    private func trash(_ paths: [String]) {
        Task { dialogs.done(await session.moveItemsToTrash(paths), failures: BulkText.notTrashed) }
    }

    private func archive(_ paths: [String]) {
        Task {
            if let outcome = await session.archiveItems(paths) {
                dialogs.done(outcome, failures: BulkText.notMoved)
            }
        }
    }
}

/// The dialogs over the notes that the window shows above its layouts (`NotesDialogsModel`): a rotation or a resize
/// swaps the layout and must not close them.
private struct NotesDialogs: ViewModifier {
    let session: VaultSession
    @Bindable var dialogs: NotesDialogsModel

    func body(content: Content) -> some View {
        content
            .noteHistory($dialogs.historyPath, in: session)
            .templateNoteSheet($dialogs.newItem, session: session) { make in
                let made = await make()
                // The window shows the note that was made, in the narrow layout too.
                if made != nil { SceneOpenedNotes.announce(session) }
                return made != nil
            }
            .newFolderPrompt(in: dialogs.newFolderParent, of: session, asking: $dialogs.isAskingFolderName)
            .sheet(item: $dialogs.moving) { model in
                BulkMoveSheet(session: session, model: model) { outcome in
                    dialogs.moving = nil
                    if let outcome { dialogs.done(outcome, failures: BulkText.notMoved) }
                }
                .onDialogPalette()
            }
            .alert(
                "The change could not be made",
                isPresented: Binding(get: { dialogs.failure != nil }, set: { if !$0 { dialogs.failure = nil } })
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(dialogs.failure ?? "")
            }
    }
}

/// The folder for a move of several notes.
private struct BulkMoveSheet: View {
    let session: VaultSession
    let model: BulkMoveModel
    /// `nil` when the move was cancelled.
    let close: (BulkOutcome?) -> Void
    @Environment(\.themePalette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(verbatim: BulkText.moveTitle(model.paths.count))
                .font(.headline)
                .foregroundStyle(palette.text)
                .accessibilityAddTraits(.isHeader)
            ScrollView {
                LazyVStack(spacing: 0) {
                    row(path: "", name: session.vault.name, depth: 0)
                    ForEach(model.folders, id: \.self) { path in
                        row(path: path, name: VaultPath.name(of: path), depth: VaultPath.components(path).count)
                    }
                }
            }
            .accessibilityLabel(Text("Into folder"))
            HStack(spacing: 8) {
                Spacer()
                // The move cannot be stopped, and its failures are reported when it is over.
                ActionButton(title: "Cancel") { close(nil) }
                    .disabled(model.phase == .applying)
                ActionButton(title: "Move", kind: .primary) { Task { await model.submit() } }
                    .disabled(!model.canSubmit)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(palette.background)
        .presentationDetents([.medium, .large])
        .flatSheet()
        .interactiveDismissDisabled(model.phase == .applying)
        .onChange(of: model.phase) { if case .done(let outcome) = model.phase { close(outcome) } }
    }

    private func row(path: String, name: String, depth: Int) -> some View {
        let chosen = VaultPath.normalized(model.destinationFolder) == VaultPath.normalized(path)
        return Button {
            model.destinationFolder = path
        } label: {
            HStack(spacing: 8) {
                Color.clear.frame(width: CGFloat(depth) * 16, height: 1)
                AppIconView(path.isEmpty ? .home : session.folderIcon(atPath: path))
                    .foregroundStyle(chosen ? palette.accentText : palette.muted)
                    .iconColumn()
                Text(verbatim: name).lineLimitForTextSize()
                Spacer(minLength: 4)
                if chosen { AppIconView(.check).foregroundStyle(palette.accentText) }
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
}

extension View {
    /// Adds the selection of more notes to the tree.
    func noteSelecting(_ session: VaultSession) -> some View {
        modifier(NoteSelecting(session: session))
    }

    /// Shows the version history, the question for a folder name and the dialogs of the selection.
    func notesDialogs(_ dialogs: NotesDialogsModel, of session: VaultSession) -> some View {
        modifier(NotesDialogs(session: session, dialogs: dialogs))
    }
}
