import AgentKit
import SharedUI
import SwiftUI
import UIKit
import VaultKit

// The history of a note on the phone and the tablet (docs/09): the saved versions, the text of the chosen one and its
// difference from the note, and the button that restores it. The model is the one of the Mac (`NoteHistoryModel`).

extension View {
    /// Shows the history of the note at `path` while it is set.
    func noteHistory(_ path: Binding<String?>, in session: VaultSession) -> some View {
        modifier(NoteHistoryPresentation(session: session, path: path))
    }
}

private struct NoteHistoryPresentation: ViewModifier {
    let session: VaultSession
    @Binding var path: String?
    @State private var model: NoteHistoryModel?
    @State private var failure: String?

    func body(content: Content) -> some View {
        content
            .task(id: path) {
                guard let path else { return }
                do {
                    let made = try await session.noteHistory(for: path)
                    guard !Task.isCancelled else { return }
                    if let made { model = made } else { self.path = nil }
                } catch {
                    failure = error.localizedDescription
                    self.path = nil
                }
            }
            .sheet(
                item: $model,
                onDismiss: { path = nil },
                content: { shown in NoteHistorySheet(session: session, model: shown) { model = nil }.onDialogPalette() }
            )
            .alert(
                "The note cannot be shown",
                isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(failure ?? "")
            }
    }
}

private struct NoteHistorySheet: View {
    let session: VaultSession
    @Bindable var model: NoteHistoryModel
    let onClose: () -> Void
    @State private var width: CGFloat = 0
    @State private var canRestore = false
    /// The text of the version the question about restoring is shown for.
    @State private var restoring: String?
    @State private var restoreRunning = false
    @State private var restoreFailure: String?
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.themePalette) private var palette

    /// The list and the version next to each other need room (the tablet); otherwise the version opens from the list.
    private var sideBySide: Bool { width >= 600 && !typeSize.isAccessibilitySize }

    var body: some View {
        NavigationStack {
            content
                .background(palette.background)
                .navigationTitle("Note History")
                .flatBar()
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { done }
                .navigationDestination(item: compactSelection) { _ in
                    HistoryVersionView(model: model, onRestore: onRestore)
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar { done }
                        .flatBar()
                        .flatBack()
                }
        }
        .onGeometryChange(
            for: CGFloat.self,
            of: { $0.size.width },
            action: { measured in width = measured }
        )
        .presentationSizing(.page)
        .task {
            canRestore = session.canRestoreNote(at: model.path)
            await model.load()
        }
        .alert(
            "Restore This Version?",
            isPresented: Binding(get: { restoring != nil }, set: { if !$0 { restoring = nil } }),
            presenting: restoring
        ) { text in
            Button("Restore") { restore(text) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text(
                """
                The whole text of the note, including its properties, is replaced with this version. \
                The present text stays in the history.
                """
            )
        }
        .background {
            // A second alert needs a view of its own.
            Color.clear.alert(
                "The version cannot be restored",
                isPresented: Binding(get: { restoreFailure != nil }, set: { if !$0 { restoreFailure = nil } })
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(restoreFailure ?? "")
            }
        }
        // Locking the note closes its history (docs/16).
        .onChange(of: session.keepsHistoryShown(of: model.path), initial: true) { _, kept in
            if !kept { onClose() }
        }
    }

    private var onRestore: ((String) -> Void)? {
        canRestore ? { restoring = $0 } : nil
    }

    private func restore(_ text: String) {
        guard !restoreRunning else { return }
        restoreRunning = true
        Task {
            defer { restoreRunning = false }
            do {
                try await session.restoreNote(at: model.path, to: text)
                onClose()
            } catch {
                restoreFailure = error.localizedDescription
            }
        }
    }

    /// The selection that pushes the version; nothing is pushed while both are side by side.
    private var compactSelection: Binding<String?> {
        Binding(
            get: { sideBySide ? nil : model.selection },
            set: { if !sideBySide { model.selection = $0 } })
    }

    @ToolbarContentBuilder private var done: some ToolbarContent {
        FlatToolbarItem(placement: .confirmationAction) { Button("Done", action: onClose) }
    }

    @ViewBuilder private var content: some View {
        if model.isLoading {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if model.sources.isEmpty {
            ScrollsAtLargeText {
                VStack(spacing: 8) {
                    Text("There are no earlier versions of this note.")
                    Text("A version is kept when you save the note in the editor (at most once in 10 minutes).")
                }
                .foregroundStyle(palette.muted)
                .multilineTextAlignment(.center)
                .padding()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else if sideBySide {
            HStack(spacing: 0) {
                list.frame(width: 260)
                Rectangle().fill(palette.border).frame(width: 1 / 3)
                HistoryVersionView(model: model, onRestore: onRestore)
            }
        } else {
            list
        }
    }

    private var list: some View {
        List(model.shownEntries) { entry in
            let selected = sideBySide && model.selection == entry.id
            Button {
                model.selection = entry.id
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.title).foregroundStyle(selected ? palette.accentText : palette.text)
                    Text(entry.detail).font(.footnote).foregroundStyle(palette.muted)
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .listRowBackground(RowBackground(selected: selected))
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
    }
}

/// The chosen version: its difference from the note or its text, and the buttons that copy the text and restore it.
private struct HistoryVersionView: View {
    let model: NoteHistoryModel
    /// Asks to restore the text of a version; `nil` when the note cannot be written.
    let onRestore: ((String) -> Void)?
    @State private var showsText = false
    @Environment(\.themePalette) private var palette

    var body: some View {
        VStack(spacing: 0) {
            if let entry = model.shownEntries.first(where: { $0.id == model.selection }) {
                Text(verbatim: entry.title + " · " + entry.detail)
                    .font(.footnote)
                    .foregroundStyle(palette.muted)
                    .padding(.horizontal)
                    .padding(.vertical, 6)
            }
            if model.versionText != nil {
                Picker("Show", selection: $showsText) {
                    Text("Changes").tag(false)
                    Text("Version Text").tag(true)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                .padding(.bottom, 8)
            }
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
            if let text = model.versionText {
                Rectangle().fill(palette.border).frame(height: 1 / 3)
                // Under each other when the large text does not leave room for both.
                ViewThatFits(in: .horizontal) {
                    HStack {
                        Spacer()
                        actions(text)
                    }
                    VStack(alignment: .trailing) { actions(text) }
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
                .padding(12)
            }
        }
        .background(palette.background)
    }

    @ViewBuilder private func actions(_ text: String) -> some View {
        ActionButton(title: "Copy Version Text") { UIPasteboard.general.string = text }
        if let onRestore {
            ActionButton(title: "Restore This Version") { onRestore(text) }
                .disabled(!model.changesNote)
        }
    }

    @ViewBuilder private var content: some View {
        if showsText, let text = model.versionText {
            lines(NoteText.withLineFeeds(text).components(separatedBy: "\n"))
        } else {
            switch model.comparison {
            case .none: message("Select a version to compare it with the note.")
            case .loading: ProgressView()
            case .same: message("The note is the same as this version.")
            case .notText: message("This version is not a text.")
            case .tooLarge: message("This version is too large to compare.")
            case .missing: message("This version could not be read.")
            case .rows(let rows):
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(rows) { row in HistoryDiffRowView(row: row) }
                    }
                }
            }
        }
    }

    private func lines(_ lines: [String]) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(lines.indices, id: \.self) { index in
                    Text(verbatim: lines[index].isEmpty ? " " : lines[index])
                        .font(.system(.footnote, design: .monospaced))
                        .foregroundStyle(palette.text)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.horizontal)
        }
    }

    private func message(_ text: LocalizedStringKey) -> some View {
        ScrollsAtLargeText {
            Text(text).foregroundStyle(palette.muted).multilineTextAlignment(.center).padding()
        }
    }
}

private struct HistoryDiffRowView: View {
    let row: HistoryDiffRow
    @Environment(\.themePalette) private var palette

    var body: some View {
        switch row.content {
        case .skipped(let count): note(Text("\(count) unchanged lines"))
        case .versionLacksFinalBreak: note(Text("The version has no line break at the end."))
        case .noteLacksFinalBreak: note(Text("The note has no line break at the end."))
        case .line(let kind, let text):
            Text(verbatim: sign(kind) + (text.isEmpty ? " " : text))
                .font(.system(.footnote, design: .monospaced))
                .foregroundStyle(palette.text)
                .padding(.horizontal, 10)
                .padding(.vertical, 1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(background(kind))
                .accessibilityLabel(spoken(kind, text))
        }
    }

    private func note(_ text: Text) -> some View {
        text.font(.caption)
            .foregroundStyle(palette.muted)
            .padding(.horizontal, 10)
            .padding(.vertical, 3)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(palette.text.opacity(0.04))
    }

    private func sign(_ kind: DiffKind) -> String {
        switch kind {
        case .added: "+ "
        case .removed: "− "
        case .same: "  "
        }
    }

    private func background(_ kind: DiffKind) -> Color {
        switch kind {
        case .added: palette.stateColors.success.opacity(0.18)
        case .removed: palette.stateColors.danger.opacity(0.18)
        case .same: .clear
        }
    }

    /// VoiceOver does not see the colors and reads the signs badly: it says what happened to the line.
    private func spoken(_ kind: DiffKind, _ text: String) -> Text {
        switch kind {
        case .added: Text("Added: \(text)")
        case .removed: Text("Removed: \(text)")
        case .same: Text(verbatim: text)
        }
    }
}
