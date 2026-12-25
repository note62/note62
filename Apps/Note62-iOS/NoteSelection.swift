import SharedUI
import SwiftUI
import VaultKit

// More notes of a list or of the tree at once (docs/09): "Select" in the menu of the list (on the phone in the long
// press of a note of the tree) turns on the standard edit mode, with pin, move, archive and the trash. The work is the one of the Mac (`VaultSession+BulkItems`).

/// Whether a list of the window is in the selection: the list then stays on its folder, also when the open note moves
/// (the notes that could not be moved stay in sight).
@MainActor
@Observable
final class ListSelectionHold {
    var isSelecting = false
}

extension EnvironmentValues {
    @Entry var selectNote: SelectNote?
}

/// Starts the selection with the note picked (the long press of a note on the phone).
struct SelectNote {
    let run: (String) -> Void
}

private struct NoteSelecting: ViewModifier {
    let session: VaultSession
    let folder: String
    let notes: [TreeItem]
    /// Whether the list has its own menu with "Select" (the tree of the phone does not).
    var showsMenu = true
    /// The notes are picked in the tree (`notes` is then empty): folders expand, files of any of them can be picked.
    var tree = false

    @State private var selecting = false
    @State private var picked: Set<String> = []
    @State private var confirming: Confirmation?
    @State private var moving: BulkMoveModel?
    @State private var failure: String?
    @Environment(\.itemActions) private var actions
    @Environment(ListSelectionHold.self) private var hold
    @Environment(\.themePalette) private var palette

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

    /// The picked notes in the order of the list.
    private var paths: [String] {
        tree ? session.pickedInTree(picked) : notes.map(\.id).filter(picked.contains)
    }

    func body(content: Content) -> some View {
        Group {
            if selecting {
                list
            } else if !showsMenu {
                content.environment(\.selectNote, startSelecting)
            } else {
                content.environment(\.selectNote, startSelecting).toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            Button("Select", icon: .checkSquare) { selecting = true }
                                .disabled(notes.isEmpty)
                        } label: {
                            Label("List Actions", icon: .more)
                        }
                    }
                }
            }
        }
        .onChange(of: folder) { finish() }
        .onChange(of: selecting, initial: true) { hold.isSelecting = selecting }
        .onAppear { hold.isSelecting = selecting }
        .onDisappear { hold.isSelecting = false }
        .onChange(of: notes.map(\.id)) { _, ids in
            if !tree { picked.formIntersection(ids) }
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
        .sheet(item: $moving) { model in
            BulkMoveSheet(session: session, model: model) { outcome in
                moving = nil
                if let outcome { done(outcome, failures: BulkText.notMoved) }
            }
        }
        .alert(
            "The change could not be made",
            isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(failure ?? "")
        }
    }

    private var startSelecting: SelectNote? {
        guard UIDevice.current.userInterfaceIdiom == .phone else { return nil }
        return SelectNote { path in
            picked = [path]
            selecting = true
        }
    }

    private var list: some View {
        List(selection: $picked) {
            if tree {
                ForEach(session.rows) { row in
                    if row.item.isFolder {
                        folderRow(row)
                    } else {
                        pickRow(row.item, depth: row.depth)
                    }
                }
            } else {
                ForEach(notes) { pickRow($0) }
            }
        }
        .environment(\.editMode, .constant(.active))
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(palette.background)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { Button("Done") { finish() } }
            ToolbarItemGroup(placement: .bottomBar) { buttons }
        }
        .toolbar(.hidden, for: .tabBar)
    }

    private func pickRow(_ note: TreeItem, depth: Int? = nil) -> some View {
        HStack(spacing: 8) {
            if let depth { TreeIndent(depth: depth) }
            AppIconView(note.treeIcon).foregroundStyle(palette.muted).iconColumn()
            Text(verbatim: note.displayName).lineLimitForTextSize()
            Spacer(minLength: 0)
            if session.isPinned(note.id) {
                AppIconView(.pinFilled, size: 14.5)
                    .foregroundStyle(palette.muted)
                    .accessibilityLabel(Text("Pinned"))
            }
        }
        .foregroundStyle(palette.text)
        .frame(minHeight: 44)
        .listRowBackground(palette.background)
        .modifier(NoteDrag(vault: session.vault.id, path: note.id, selection: picked.contains(note.id) ? paths : []))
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
                    AppIconView(row.item.treeIcon).foregroundStyle(palette.muted).iconColumn()
                    Text(verbatim: row.item.treeTitle).lineLimitForTextSize()
                }
                Spacer(minLength: 0)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(palette.text)
        .accessibilityValue(row.isExpanded ? Text("Expanded") : Text("Collapsed"))
        .selectionDisabled()
        .listRowBackground(palette.background)
    }

    @ViewBuilder private var buttons: some View {
        let pins = session.pinsSelection(paths)
        Button(pins ? "Pin" : "Unpin", icon: pins ? .pin : .unpin) {
            session.setPinned(paths, pins)
            finish()
        }
        .disabled(session.pinnable(paths).isEmpty)
        Spacer()
        Button("Move…", icon: .folder, action: move).disabled(picked.isEmpty)
        Spacer()
        Button("Move to Archive", icon: .archive, action: askArchive).disabled(picked.isEmpty)
        Spacer()
        Button("Move to Trash", icon: .trash, action: askTrash)
            .keyboardShortcut(.delete, modifiers: .command)
            .disabled(picked.isEmpty)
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
            finish()
        } else {
            moving = session.bulkMoveModel(for: paths)
        }
    }

    private func askTrash() {
        let plan = session.bulkTrashPlan(for: paths)
        if plan.targets.isEmpty {
            failure = BulkText.notTrashed(plan.refused)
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
        Task { done(await session.moveItemsToTrash(paths), failures: BulkText.notTrashed) }
    }

    private func archive(_ paths: [String]) {
        Task {
            if let outcome = await session.archiveItems(paths) { done(outcome, failures: BulkText.notMoved) }
        }
    }

    /// What could not be handled stays picked and is named; otherwise the selection is over.
    private func done(_ outcome: BulkOutcome, failures message: ([BulkFailure]) -> String) {
        guard !outcome.failures.isEmpty else { return finish() }
        picked = Set(outcome.failures.map(\.path))
        failure = message(outcome.failures)
    }

    private func finish() {
        selecting = false
        picked = []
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
                AppIconView(path.isEmpty ? .inbox : .folder)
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
    /// Adds the selection of more notes to a list of notes.
    func noteSelecting(
        _ session: VaultSession, folder: String, notes: [TreeItem], showsMenu: Bool = true, tree: Bool = false
    ) -> some View {
        modifier(NoteSelecting(session: session, folder: folder, notes: notes, showsMenu: showsMenu, tree: tree))
    }
}
