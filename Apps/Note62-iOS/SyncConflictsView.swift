import LockKit
import SharedUI
import SwiftUI
import SyncKit

/// The conflicts of the synchronization (docs/06, docs/09): the list, and one level down the two versions of a note
/// and the three ways to settle it. All logic is in `ConflictsModel` (SharedUI), the same as the Mac window.
struct SyncConflictsView: View {
    let session: VaultSession
    @State private var model: ConflictsModel?
    @Environment(\.themePalette) private var palette

    var body: some View {
        Group {
            if let model {
                ConflictsContent(model: model, service: session.sync, vaultName: session.vault.name)
            } else {
                ContentUnavailableView(
                    "No Synchronization", systemImage: "arrow.triangle.2.circlepath",
                    description: Text("Open a vault with synchronization to see its conflicts."))
            }
        }
        .navigationTitle("Conflicts")
        .navigationBarTitleDisplayMode(.inline)
        .background(palette.background)
        .onAppear { if model == nil { model = session.makeConflictsModel() } }
    }
}

private struct ConflictsContent: View {
    let model: ConflictsModel
    let service: SyncService?
    let vaultName: String
    @State private var opened: ConflictRoute?
    @Environment(\.themePalette) private var palette

    var body: some View {
        List {
            if let problem = model.problem {
                Section { Text(problem.message).foregroundStyle(.orange) }
            }
            if !model.open.isEmpty {
                Section {
                    ForEach(model.open) { row in link(row) }
                } header: {
                    Text("\(model.open.count) conflicts")
                }
            }
            if !model.resolved.isEmpty {
                Section {
                    ForEach(model.resolved) { row in link(row) }
                } header: {
                    Text("Recently Settled")
                }
            }
        }
        .scrollContentBackground(.hidden)
        .overlay { empty }
        .navigationDestination(item: $opened) { route in
            ConflictDetailView(model: model, id: route.id)
        }
        // The list is read when the screen comes up (again, after a conflict was settled in the detail). Nothing that
        // was decrypted for it stays in memory when it is left for good (the detail is not leaving it).
        .onAppear { Task { await model.windowDidOpen() } }
        .onDisappear { if opened == nil { model.windowDidClose() } }
        // A run that found (or settled) conflicts changes the number, and the list is read again when a run ends.
        .onChange(of: service?.openConflicts) { _, _ in Task { await model.reload() } }
        .onChange(of: service?.isRunning) { was, running in
            if was == true, running == false { Task { await model.reload() } }
        }
        .background(palette.background)
    }

    private func link(_ row: ConflictRow) -> some View {
        Button {
            opened = ConflictRoute(id: row.id)
        } label: {
            HStack {
                ConflictRowView(row: row)
                Spacer()
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private var empty: some View {
        if model.open.isEmpty, model.resolved.isEmpty {
            if model.problem != nil {
                ContentUnavailableView {
                    Label("The Conflicts Could Not Be Read", systemImage: "exclamationmark.triangle")
                } actions: {
                    ActionButton(title: "Try Again") { Task { await model.reload() } }
                }
            } else if !model.hasLoaded {
                VStack(spacing: 10) {
                    ProgressView()
                    Text("Loading conflicts… A synchronization may be running.").foregroundStyle(palette.muted)
                }
            } else {
                ContentUnavailableView(
                    "No Conflicts", systemImage: "checkmark.circle",
                    description: Text(
                        "A note that changed on two devices at once shows up here, with both versions to choose from."
                    ))
            }
        }
    }
}

struct ConflictRoute: Hashable {
    let id: String
}

private struct ConflictRowView: View {
    let row: ConflictRow

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 5) {
                if row.isLocked { Image(systemName: "lock.fill").imageScale(.small).foregroundStyle(.secondary) }
                Text(LockedNoteName.stem(row.name)).fontWeight(.medium).lineLimit(1)
            }
            HStack(spacing: 4) {
                if !row.folder.isEmpty { Text(row.folder).lineLimit(1).truncationMode(.head) }
                if let resolution = row.resolution {
                    Text(resolution.title)
                } else {
                    Text(row.createdAt, format: .relative(presentation: .named))
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .frame(minHeight: 44, alignment: .leading)
    }
}

extension ConflictResolutionKind {
    var title: LocalizedStringKey {
        switch self {
        case .keepMine: "Kept mine"
        case .keepRemote: "Kept remote"
        case .keepBoth: "Kept both"
        case .custom: "Edited by hand"
        }
    }
}

extension ConflictProblem {
    var message: LocalizedStringKey {
        switch self {
        case .busy: "Synchronization is running. Try again in a moment."
        case .alreadyResolved: "This conflict was changed elsewhere in the meantime. The list is up to date."
        case .changedMeanwhile:
            // swiftlint:disable:next line_length
            "The note changed while the conflict was being settled. The conflict is still open and shows what the note is now; the version that was replaced is in the history."
        case .rollbackFailed:
            // swiftlint:disable:next line_length
            "The conflict could not be settled and the note could not be put back as it was. The conflict is still open; the note stays as the failed step left it, and its previous version is in the history."
        case .unsavedNote:
            // swiftlint:disable:next line_length
            "A note with unsaved changes (open, or closed a moment ago) could not be saved, or its editor has a conflict of its own. Nothing was changed; deal with that first."
        case .contentMissing: "A version of this note is no longer stored."
        case .other(let message): LocalizedStringKey(message)
        }
    }
}
