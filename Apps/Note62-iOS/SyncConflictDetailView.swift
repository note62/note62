import LockKit
import SharedUI
import SwiftUI
import SyncKit

/// One conflict: the notes of the two versions (one at a time, a phone is too narrow for two columns) and the three
/// ways to settle it. What is shown comes from `ConflictsModel`.
struct ConflictDetailView: View {
    let model: ConflictsModel
    let id: String
    @State private var side = Side.mine
    @Environment(\.dismiss) private var dismiss
    @Environment(\.themePalette) private var palette

    enum Side: Hashable {
        case mine
        case remote
    }

    var body: some View {
        Group {
            if let row = model.selectedRow, row.id == id {
                content(row)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(palette.background)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: id) { await model.select(id) }
        // Settling or taking back a conflict moves the selection of the model to another one (or none): this screen
        // is for `id` only, so it gives way to the list, which shows the new state.
        .onChange(of: model.selection) { _, selection in
            if selection != id { dismiss() }
        }
    }

    private func content(_ row: ConflictRow) -> some View {
        VStack(spacing: 0) {
            header(row)
            notices(row)
            if let preview = model.preview, preview.id == row.id {
                comparison(preview)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { footer(row) }
        .navigationTitle(LockedNoteName.stem(row.name))
    }

    private func header(_ row: ConflictRow) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                if !row.folder.isEmpty { Text(row.folder + " ·") }
                Text("Found on \(row.device)")
                Text(row.createdAt, format: .relative(presentation: .named))
            }
            .font(.callout)
            .foregroundStyle(palette.muted)
            if !row.isOpen {
                ActionButton(title: "Undo Resolution") { Task { await model.undo(row.id) } }
                    .disabled(model.isWorking)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    @ViewBuilder private func notices(_ row: ConflictRow) -> some View {
        VStack(spacing: 8) {
            if let problem = model.problem {
                SyncNotice(symbol: "exclamationmark.triangle.fill", tint: .orange, text: problem.message) {
                    model.dismissProblem()
                }
            }
            if row.isOpen, model.selectedNoteIsDirty {
                SyncNotice(
                    symbol: "info.circle.fill", tint: palette.accent,
                    text: "This note is open with unsaved changes. They are saved first and kept in the history.")
            }
            if row.isOpen, model.preview?.mineChangedSinceConflict == true {
                SyncNotice(
                    symbol: "info.circle.fill", tint: palette.accent,
                    text: "The note changed on this device after the conflict was found. You see the current version.")
            }
            if row.isOpen, model.preview?.mine == .missing {
                SyncNotice(
                    symbol: "info.circle.fill", tint: palette.accent,
                    text:
                        // swiftlint:disable:next line_length
                        "This note is not on this device any more (deleted or moved). Keep Mine keeps it deleted and moves the remote copy to the trash; Keep Remote brings the remote version back."
                )
            }
            if row.isOpen, model.preview?.remoteCopyDiffers == true, model.preview?.remote != .missing {
                SyncNotice(
                    symbol: "info.circle.fill", tint: palette.accent,
                    text:
                        // swiftlint:disable:next line_length
                        "The copy of the remote version next to the note was changed or removed. Keep Remote installs the remote version as it arrived, not the copy."
                )
            }
            if row.isLocked, model.preview?.isHidden == true {
                SyncNotice(
                    symbol: "lock.fill", tint: palette.muted,
                    text:
                        // swiftlint:disable:next line_length
                        "The content of a locked note is not shown. Unlock the notes to compare the versions; the conflict can be settled without it."
                )
            }
        }
        .padding(.horizontal, 16)
    }

    @ViewBuilder private func comparison(_ preview: ConflictPreview) -> some View {
        if preview.isSizeOnly {
            SizeOnlyComparison(preview: preview)
        } else if let message = placeholder(preview) {
            VStack(spacing: 8) {
                Image(systemName: message.symbol).font(.largeTitle).foregroundStyle(palette.faint)
                Text(message.text).foregroundStyle(palette.muted).multilineTextAlignment(.center)
            }
            .padding(30)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(spacing: 0) {
                Picker("Version", selection: $side) {
                    Text("My Version").tag(Side.mine)
                    Text("Remote Version").tag(Side.remote)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                Text(sideNote(preview)).font(.caption).foregroundStyle(palette.muted)
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(preview.rows) { row in
                            let line = side == .mine ? row.mine : row.remote
                            Text(line.map { $0.isEmpty ? " " : $0 } ?? " ")
                                .font(.system(size: 13, design: .monospaced))
                                .foregroundStyle(palette.text)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 2)
                                .frame(maxWidth: .infinity, minHeight: 20, alignment: .leading)
                                .background(background(line, kind: row.kind))
                        }
                    }
                }
                .textSelection(.enabled)
            }
        }
    }

    private func sideNote(_ preview: ConflictPreview) -> LocalizedStringKey {
        switch side {
        case .mine: preview.mine == .missing ? "Not on this device any more" : "On this device"
        case .remote: preview.remote == .missing ? "Not stored any more" : "From the server"
        }
    }

    private func placeholder(_ preview: ConflictPreview) -> (symbol: String, text: LocalizedStringKey)? {
        switch (preview.mine, preview.remote) {
        case (.locked, _), (_, .locked): ("lock.fill", "This note is locked.")
        case (.undecryptable, _), (_, .undecryptable):
            ("lock.trianglebadge.exclamationmark", "The unlocked keys cannot open this version.")
        case (.missing, .missing): ("questionmark.folder", "Neither version is there any more.")
        default: nil
        }
    }

    private func background(_ line: String?, kind: ConflictDiffRow.Kind) -> Color {
        guard kind != .same else { return .clear }
        // An empty side of a one-sided change is grey, the side with the line is tinted.
        guard line != nil else { return palette.text.opacity(0.04) }
        return side == .mine ? Color.orange.opacity(0.18) : palette.accent.opacity(0.16)
    }

    private func footer(_ row: ConflictRow) -> some View {
        VStack(spacing: 8) {
            if let resolution = row.resolution {
                Label(resolution.title, systemImage: "checkmark.circle.fill").foregroundStyle(palette.muted)
            } else {
                Text("Choose the version to keep. The version you do not keep stays in the history.")
                    .font(.callout)
                    .foregroundStyle(palette.muted)
                HStack {
                    ActionButton(title: "Keep Both") { Task { await model.resolve(.keepBoth) } }
                    ActionButton(title: "Keep Remote") { Task { await model.resolve(.keepRemote) } }
                        .disabled(model.preview?.remote == .missing)
                    ActionButton(title: "Keep Mine", kind: .primary) { Task { await model.resolve(.keepMine) } }
                }
            }
        }
        .disabled(model.isWorking)
        .padding(12)
        .frame(maxWidth: .infinity)
        .background(palette.chrome)
    }
}

private struct SyncNotice: View {
    let symbol: String
    let tint: Color
    let text: LocalizedStringKey
    var dismiss: (() -> Void)?
    @Environment(\.themePalette) private var palette

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol).foregroundStyle(tint)
            Text(text).font(.callout).foregroundStyle(palette.text).frame(maxWidth: .infinity, alignment: .leading)
            if let dismiss {
                Button(action: dismiss) { Image(systemName: "xmark").frame(minWidth: 44, minHeight: 44) }
                    .buttonStyle(.plain)
                    .foregroundStyle(palette.muted)
                    .accessibilityLabel("Dismiss")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 8).fill(tint.opacity(0.12)))
    }
}

/// A file that is not a text (an image, a PDF, an archive): no comparison of content, only what is known about each
/// version, so the user can choose.
private struct SizeOnlyComparison: View {
    let preview: ConflictPreview
    @Environment(\.themePalette) private var palette

    private var isLarge: Bool {
        if case .tooLarge = preview.mine { return true }
        if case .tooLarge = preview.remote { return true }
        return false
    }

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "doc").font(.largeTitle).foregroundStyle(palette.faint)
            Text(
                isLarge
                    ? "The file is too large to compare here. Choose the version to keep."
                    : "Not a text file. The versions cannot be compared; choose the one to keep."
            )
            .foregroundStyle(palette.muted)
            .multilineTextAlignment(.center)
            VStack(alignment: .leading, spacing: 10) {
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
            Text(title).fontWeight(.semibold).foregroundStyle(palette.text)
            switch content {
            case .binary(let count), .tooLarge(let count):
                Text(Int64(count), format: .byteCount(style: .file)).foregroundStyle(palette.muted)
            case .missing:
                Text("Not there any more").foregroundStyle(palette.muted)
            default:
                EmptyView()
            }
            if let date {
                HStack(spacing: 4) {
                    Text(dateLabel)
                    Text(date, format: .dateTime.day().month().year().hour().minute())
                }
                .foregroundStyle(palette.muted)
            }
        }
        .font(.callout)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(palette.control))
    }
}
