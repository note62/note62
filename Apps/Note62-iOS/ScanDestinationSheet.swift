import SharedUI
import SwiftUI

/// "Where should the scan go?" after the pages of a scanned document are confirmed (docs/09). The pages are kept on
/// the device while it is open; only an explicit discard gives them up.
private struct ScanDestinationSheet: View {
    let model: QuickCaptureModel
    let session: VaultSession
    let scan: PendingScan

    @State private var choosesNote = false
    @State private var asksToDiscard = false
    @Environment(\.themePalette) private var palette

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 12) {
                    Text("Where should the scan go?")
                        .font(.headline)
                        .foregroundStyle(palette.text)
                        .accessibilityAddTraits(.isHeader)
                    ForEach(scan.question.choices, id: \.self) { choice in button(for: choice) }
                    if scan.question.dailyNoteIsProtected {
                        note("Today's daily note is protected, and a protected note takes no attachments here.")
                    }
                    if let failure = model.scanFailure {
                        note(verbatim: QuickCaptureText.message(for: failure))
                        if scan.isKept { ActionButton(title: "Save Later") { model.keepScanForLater() } }
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(20)
                .disabled(model.isSaving)
            }
            .background(palette.background)
            .navigationTitle("Scan Document")
            .flatBar()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                FlatToolbarItem(placement: .cancellationAction) {
                    ActionButton(title: "Cancel") { asksToDiscard = true }
                }
            }
            .navigationDestination(isPresented: $choosesNote) {
                ScanNotePicker(session: session) { path in
                    choosesNote = false
                    store(.note(path))
                }
                .flatBack()
            }
            .confirmationDialog("Discard the scanned pages?", isPresented: $asksToDiscard, titleVisibility: .visible) {
                Button("Discard", role: .destructive) { model.discardScan() }
                Button("Cancel", role: .cancel) {}
            }
        }
        .interactiveDismissDisabled()
        .presentationDetents([.medium, .large])
        .flatSheet()
    }

    @ViewBuilder private func button(for choice: ScanQuestion.Choice) -> some View {
        let isDefault = choice == scan.question.preferred
        ActionButton(title: title(of: choice), kind: isDefault ? .primary : .secondary) {
            switch choice {
            case .dailyNote: store(.dailyNote)
            case .inbox: store(.inbox)
            case .otherNote: choosesNote = true
            }
        }
        .keyboardShortcut(isDefault ? .defaultAction : nil)
        .accessibilityHint(isDefault ? Text("Default") : Text(verbatim: ""))
    }

    private func title(of choice: ScanQuestion.Choice) -> LocalizedStringKey {
        switch choice {
        case .dailyNote: "Today's Daily Note"
        case .inbox: "New Note in the Inbox"
        case .otherNote: "Another Note…"
        }
    }

    private func note(_ text: LocalizedStringKey) -> some View {
        Text(text).font(.callout).foregroundStyle(palette.muted).multilineTextAlignment(.center)
    }

    private func note(verbatim text: String) -> some View {
        Text(verbatim: text).font(.callout).foregroundStyle(palette.text).multilineTextAlignment(.center)
    }

    private func store(_ destination: ScanDestination) {
        Task { await model.storeScan(to: destination) }
    }
}

/// The search of notes (the one of Quick Open) for the note that gets a scan.
private struct ScanNotePicker: View {
    let session: VaultSession
    let choose: (String) -> Void

    @State private var model: QuickOpenModel
    @FocusState private var searching: Bool
    @Environment(\.themePalette) private var palette

    init(session: VaultSession, choose: @escaping (String) -> Void) {
        self.session = session
        self.choose = choose
        _model = State(initialValue: QuickOpenModel(recents: session.recentPaths))
    }

    var body: some View {
        List(model.results) { result in
            Button {
                choose(result.path)
            } label: {
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: result.title).lineLimitForTextSize()
                    if !result.folder.isEmpty {
                        Text(verbatim: result.folder).font(.caption).foregroundStyle(palette.muted)
                            .lineLimitForTextSize()
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(palette.background)
        .navigationTitle("Another Note…")
        .flatBar()
        .flatSearch(text: $model.query, focus: $searching)
        .task(id: session.indexRevision) {
            let all = await session.quickOpenCandidates(viewedFiles: false)
            model.setCandidates(all.filter { session.acceptsScan($0.path) })
        }
    }
}

extension View {
    /// The question of a scan that waits for its destination.
    func scanDestinationSheet(_ model: QuickCaptureModel, session: VaultSession) -> some View {
        sheet(item: Binding(get: { model.pendingScan }, set: { _ in })) { scan in
            ScanDestinationSheet(model: model, session: session, scan: scan)
        }
    }
}
