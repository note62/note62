import AppKit
import LockKit
import SharedUI
import SwiftUI
import SyncKit
import ThemeKit

/// The window of the synchronization conflicts (docs/06, docs/09): the list on the left, the two versions side by
/// side on the right and the three ways to settle one. All logic is in `ConflictsModel` (SharedUI).
struct ConflictsWindowView: View {
    @Environment(ActiveSync.self) private var active
    @Environment(AppearanceModel.self) private var appearance
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.dismissWindow) private var dismissWindow

    private var chrome: ChromePalette { ChromePalette(appearance.active(colorScheme, contrast)) }

    private func cachedModel(for session: VaultSession) -> ConflictsModel? {
        ConflictsModelCache.model(for: session)
    }

    var body: some View {
        Group {
            if let session = active.conflictsSession, !session.isStopped, let model = cachedModel(for: session) {
                ConflictsContent(model: model, service: session.sync, vaultName: session.vault.name)
                    .id(ObjectIdentifier(session))
            } else {
                ContentUnavailableView(
                    "No Synchronization", systemImage: "arrow.triangle.2.circlepath",
                    description: Text("Open a vault with synchronization to see its conflicts."))
            }
        }
        // The vault of the window was closed (its session stopped): the window lets go of it and closes.
        .onChange(of: active.conflictsSession?.isStopped == true) { _, stopped in
            guard stopped else { return }
            active.conflictsSession = nil
            dismissWindow(id: WindowID.conflicts)
        }
        .frame(minWidth: 820, minHeight: 460)
        .background(chrome.background)
        .environment(\.chrome, chrome)
        .preferredColorScheme(appearance.preferredColorScheme)
        .tint(appearance.active(colorScheme, contrast).tint)
    }
}

/// One model per vault session: closing and opening the window keeps the selection, and the model is not made
/// again with every redraw of the window.
@MainActor
private enum ConflictsModelCache {
    private static var models: [ObjectIdentifier: (session: Weak, model: ConflictsModel)] = [:]

    final class Weak {
        weak var session: VaultSession?
        init(_ session: VaultSession) { self.session = session }
    }

    static func model(for session: VaultSession) -> ConflictsModel? {
        models = models.filter { $0.value.session.session != nil }
        let key = ObjectIdentifier(session)
        if let cached = models[key] { return cached.model }
        guard let model = session.makeConflictsModel() else { return nil }
        models[key] = (Weak(session), model)
        return model
    }
}

private struct ConflictsContent: View {
    let model: ConflictsModel
    let service: SyncService?
    let vaultName: String
    @Environment(\.chrome) private var chrome

    var body: some View {
        HStack(spacing: 0) {
            ConflictList(model: model, vaultName: vaultName)
                .frame(width: 270)
            chrome.hairline.frame(width: 1)
            Group {
                if let row = model.selectedRow {
                    ConflictDetailView(model: model, row: row)
                } else {
                    EmptyConflicts(model: model)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .task { await model.windowDidOpen() }
        // Nothing that was decrypted for the window stays in memory when it is closed, and nothing is stored later.
        .onDisappear { model.windowDidClose() }
        // A run that found (or settled) conflicts changes the number in the pill, and the list is read again when a
        // run ends (the window may have been opened during it).
        .onChange(of: service?.openConflicts) { _, _ in
            Task { await model.reload() }
        }
        .onChange(of: service?.isRunning) { was, running in
            if was == true, running == false { Task { await model.reload() } }
        }
    }
}

/// Nothing is selected: the list is loading, could not be read (and why), or really is empty.
private struct EmptyConflicts: View {
    let model: ConflictsModel
    @Environment(\.chrome) private var chrome

    var body: some View {
        if let problem = model.problem {
            ContentUnavailableView {
                Label("The Conflicts Could Not Be Read", systemImage: "exclamationmark.triangle")
            } description: {
                Text(problem.message)
            } actions: {
                Button("Try Again") { Task { await model.reload() } }
                    .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
            }
        } else if !model.hasLoaded {
            VStack(spacing: 10) {
                ProgressView()
                Text("Loading conflicts… A synchronization may be running.").foregroundStyle(chrome.muted)
            }
        } else {
            ContentUnavailableView(
                "No Conflicts", systemImage: "checkmark.circle",
                description: Text(
                    !model.resolved.isEmpty
                        ? "All conflicts are settled. A settled conflict can be taken back from the list for 30 days."
                        : "A note that changed on two devices at once shows up here, with both versions to choose from."
                ))
        }
    }
}

// MARK: - List

private struct ConflictList: View {
    let model: ConflictsModel
    let vaultName: String
    @Environment(\.chrome) private var chrome

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                Text(vaultName).chromeFont(13, .semibold).foregroundStyle(chrome.text)
                    .lineLimit(1)
                    .padding(.horizontal, 8)
                    .padding(.bottom, 2)
                header(Text("\(model.open.count) conflicts"))
                ForEach(model.open) { row in item(row) }
                if !model.resolved.isEmpty {
                    header(Text("Recently Settled")).padding(.top, 10)
                    ForEach(model.resolved) { row in item(row) }
                }
            }
            .padding(10)
        }
        .background(chrome.chrome)
    }

    private func header(_ title: Text) -> some View {
        title
            .font(.caption.weight(.semibold))
            .foregroundStyle(chrome.muted)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
    }

    private func item(_ row: ConflictRow) -> some View {
        let selected = model.selection == row.id
        return Button {
            Task { await model.select(row.id) }
        } label: {
            ConflictRowView(row: row)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 7).fill(selected ? chrome.accentSoft : .clear))
                .contentShape(RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct ConflictRowView: View {
    let row: ConflictRow
    @Environment(\.chrome) private var chrome

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 5) {
                if row.isLocked { Image(systemName: "lock.fill").imageScale(.small).foregroundStyle(chrome.muted) }
                Text(LockedNoteName.stem(row.name)).fontWeight(.medium).foregroundStyle(chrome.text).lineLimit(1)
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
            .foregroundStyle(chrome.muted)
        }
    }
}

extension ConflictResolutionKind {
    fileprivate var title: LocalizedStringKey {
        switch self {
        case .keepMine: "Kept mine"
        case .keepRemote: "Kept remote"
        case .keepBoth: "Kept both"
        case .custom: "Edited by hand"
        }
    }
}

// MARK: - Detail

private struct ConflictDetailView: View {
    let model: ConflictsModel
    let row: ConflictRow
    @Environment(\.chrome) private var chrome

    var body: some View {
        VStack(spacing: 0) {
            header
            chrome.hairline.frame(height: 1)
            notices
            if let preview = model.preview, preview.id == row.id {
                ComparisonView(preview: preview)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            chrome.hairline.frame(height: 1)
            footer
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(LockedNoteName.stem(row.name)).chromeFont(16, .semibold).foregroundStyle(chrome.text)
                HStack(spacing: 4) {
                    if !row.folder.isEmpty { Text(row.folder + " ·") }
                    Text("Found on \(row.device)")
                    Text(row.createdAt, format: .relative(presentation: .named))
                }
                .font(.callout)
                .foregroundStyle(chrome.muted)
            }
            Spacer()
            if row.isOpen == false {
                Button("Undo Resolution") { Task { await model.undo(row.id) } }
                    .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
                    .disabled(model.isWorking)
                    .help("Take the resolution back: the note and its copy are as they were")
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
    }

    @ViewBuilder private var notices: some View {
        VStack(spacing: 8) {
            if let problem = model.problem {
                Notice(symbol: "exclamationmark.triangle.fill", tint: .orange, text: problem.message) {
                    model.dismissProblem()
                }
            }
            if row.isOpen, model.selectedNoteIsDirty {
                Notice(
                    symbol: "info.circle.fill", tint: chrome.accent,
                    text: "This note is open with unsaved changes. They are saved first and kept in the history.")
            }
            if row.isOpen, model.preview?.mineChangedSinceConflict == true {
                Notice(
                    symbol: "info.circle.fill", tint: chrome.accent,
                    text: "The note changed on this Mac after the conflict was found. You see the current version.")
            }
            if row.isOpen, model.preview?.mine == .missing {
                Notice(
                    symbol: "info.circle.fill", tint: chrome.accent,
                    text:
                        // swiftlint:disable:next line_length
                        "This note is not on this Mac any more (deleted or moved). Keep Mine keeps it deleted and moves the remote copy to the trash; Keep Remote brings the remote version back."
                )
            }
            if row.isOpen, model.preview?.remoteCopyDiffers == true, model.preview?.remote != .missing {
                Notice(
                    symbol: "info.circle.fill", tint: chrome.accent,
                    text:
                        // swiftlint:disable:next line_length
                        "The copy of the remote version next to the note was changed or removed. Keep Remote installs the remote version as it arrived, not the copy."
                )
            }
            if row.isLocked, model.preview?.isHidden == true {
                Notice(
                    symbol: "lock.fill", tint: chrome.muted,
                    text:
                        // swiftlint:disable:next line_length
                        "The content of a locked note is not shown. Unlock the notes to compare the versions; the conflict can be settled without it."
                )
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 10)
    }

    private var footer: some View {
        HStack(spacing: 10) {
            if let resolution = row.resolution {
                Label(resolution.title, systemImage: "checkmark.circle.fill").foregroundStyle(chrome.muted)
            } else {
                Text("Choose the version to keep. The version you do not keep stays in the history.")
                    .font(.callout)
                    .foregroundStyle(chrome.muted)
                    .lineLimit(2)
            }
            Spacer()
            if row.isOpen {
                Button("Keep Both") { Task { await model.resolve(.keepBoth) } }
                    .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
                    .help("Both files stay as notes; the copy keeps “konflikt” in its name")
                Button("Keep Remote") { Task { await model.resolve(.keepRemote) } }
                    .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
                    .help("The remote version replaces this one; yours stays in the history")
                    .disabled(model.preview?.remote == .missing)
                Button("Keep Mine") { Task { await model.resolve(.keepMine) } }
                    .buttonStyle(AppButtonStyle(.primary, palette: chrome))
                    .help("Your version stays; the remote one goes to the trash and stays in the history")
                    .keyboardShortcut(.defaultAction)
            }
        }
        .disabled(model.isWorking)
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(chrome.chrome)
    }
}

extension ConflictProblem {
    fileprivate var message: LocalizedStringKey {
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

private struct Notice: View {
    let symbol: String
    let tint: Color
    let text: LocalizedStringKey
    var dismiss: (() -> Void)?
    @Environment(\.chrome) private var chrome

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol).foregroundStyle(tint)
            Text(text).font(.callout).foregroundStyle(chrome.text).frame(maxWidth: .infinity, alignment: .leading)
            if let dismiss {
                Button(action: dismiss) { Image(systemName: "xmark") }
                    .buttonStyle(.plain)
                    .foregroundStyle(chrome.muted)
                    .accessibilityLabel("Dismiss")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 8).fill(tint.opacity(0.12)))
    }
}

// MARK: - Comparison

/// The two versions side by side. Lines that differ are tinted; the last synchronized version is below, folded.
private struct ComparisonView: View {
    let preview: ConflictPreview
    @State private var showsBase = false
    @Environment(\.chrome) private var chrome

    var body: some View {
        if preview.isSizeOnly {
            SizeOnlyComparison(preview: preview)
        } else if let message = placeholder {
            VStack(spacing: 8) {
                Image(systemName: message.symbol).font(.largeTitle).foregroundStyle(chrome.faint)
                Text(message.text).foregroundStyle(chrome.muted).multilineTextAlignment(.center)
            }
            .padding(30)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    columnTitle(
                        "My Version", note: preview.mine == .missing ? "Not on this Mac any more" : "On this Mac")
                    columnTitle(
                        "Remote Version", note: preview.remote == .missing ? "Not stored any more" : "From the server")
                }
                chrome.hairline.frame(height: 1)
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(preview.rows) { row in
                            HStack(spacing: 0) {
                                cell(row.mine, kind: row.kind, mine: true)
                                chrome.hairline.frame(width: 1)
                                cell(row.remote, kind: row.kind, mine: false)
                            }
                        }
                    }
                }
                .textSelection(.enabled)
                if let base = preview.base {
                    chrome.hairline.frame(height: 1)
                    DisclosureGroup(isExpanded: $showsBase) {
                        ScrollView {
                            Text(base)
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundStyle(chrome.muted)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled)
                        }
                        .frame(maxHeight: 130)
                    } label: {
                        Text("Last Synchronized Version").font(.callout).foregroundStyle(chrome.muted)
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 8)
                }
            }
        }
    }

    private var placeholder: (symbol: String, text: LocalizedStringKey)? {
        switch (preview.mine, preview.remote) {
        case (.locked, _), (_, .locked):
            return ("lock.fill", "This note is locked.")
        case (.undecryptable, _), (_, .undecryptable):
            return ("lock.trianglebadge.exclamationmark", "The unlocked keys cannot open this version.")
        case (.missing, .missing):
            return ("questionmark.folder", "Neither version is there any more.")
        case (.text, .text):
            return nil
        default:
            return nil
        }
    }

    private func columnTitle(_ title: LocalizedStringKey, note: LocalizedStringKey) -> some View {
        HStack(spacing: 6) {
            Text(title).fontWeight(.semibold)
            Text(note).foregroundStyle(chrome.muted)
        }
        .font(.callout)
        .padding(.horizontal, 18)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func cell(_ line: String?, kind: ConflictDiffRow.Kind, mine: Bool) -> some View {
        Text(line.map { $0.isEmpty ? " " : $0 } ?? " ")
            .font(.system(size: 12.5, design: .monospaced))
            .foregroundStyle(chrome.text)
            .padding(.horizontal, 18)
            .padding(.vertical, 2)
            .frame(maxWidth: .infinity, minHeight: 20, alignment: .leading)
            .background(background(line, kind: kind, mine: mine))
    }

    private func background(_ line: String?, kind: ConflictDiffRow.Kind, mine: Bool) -> Color {
        guard kind != .same else { return .clear }
        // An empty side of a one-sided change is grey, the side with the line is tinted.
        guard line != nil else { return chrome.text.opacity(0.04) }
        return mine ? Color.orange.opacity(0.18) : chrome.accent.opacity(0.16)
    }
}

/// A file that is not a text (an image, a PDF, an archive): no comparison of content, only what is known about each
/// version, so the user can choose.
private struct SizeOnlyComparison: View {
    let preview: ConflictPreview
    @Environment(\.chrome) private var chrome

    private var isLarge: Bool {
        if case .tooLarge = preview.mine { return true }
        if case .tooLarge = preview.remote { return true }
        return false
    }

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "doc").font(.largeTitle).foregroundStyle(chrome.faint)
            Text(
                isLarge
                    ? "The file is too large to compare here. Choose the version to keep."
                    : "Not a text file. The versions cannot be compared; choose the one to keep."
            )
            .foregroundStyle(chrome.muted)
            .multilineTextAlignment(.center)
            HStack(alignment: .top, spacing: 14) {
                card("My Version", content: preview.mine, date: preview.mineModified, dateLabel: "Changed")
                card("Remote Version", content: preview.remote, date: preview.remoteReceived, dateLabel: "Received")
            }
        }
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func card(
        _ title: LocalizedStringKey, content: ConflictContent, date: Date?, dateLabel: LocalizedStringKey
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).fontWeight(.semibold).foregroundStyle(chrome.text)
            switch content {
            case .binary(let count), .tooLarge(let count):
                Text(Int64(count), format: .byteCount(style: .file)).foregroundStyle(chrome.muted)
            case .missing:
                Text("Not there any more").foregroundStyle(chrome.muted)
            default:
                EmptyView()
            }
            if let date {
                HStack(spacing: 4) {
                    Text(dateLabel)
                    Text(date, format: .dateTime.day().month().year().hour().minute())
                }
                .foregroundStyle(chrome.muted)
            }
        }
        .font(.callout)
        .padding(12)
        .frame(width: 210, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(chrome.control))
    }
}
