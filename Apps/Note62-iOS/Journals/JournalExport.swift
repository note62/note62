import PreviewKit
import SharedUI
import SwiftUI
import ThemeKit

/// The export of a journal as PDF on the iPhone and iPad (ADR 0015, J9): the question about a protected one and the
/// share sheet, for all views of a window.
struct JournalExportSupport: ViewModifier {
    let session: VaultSession
    let host: PreviewHost
    @State private var model = JournalExportModel()
    /// The protected journal the person is asked about.
    @State private var asked: String?
    @State private var anchor = ViewAnchor()
    @Environment(AppearanceModel.self) private var appearance
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        content
            .environment(
                \.exportJournal,
                EnvironmentAction { path in
                    guard !model.isBusy, session.canExportJournal(path) else { return }
                    if session.journalExportNeedsConfirmation(path) {
                        asked = path
                    } else {
                        export(path, confirmed: false)
                    }
                }
            )
            .background { ViewAnchorReader(anchor: anchor) }
            .journalExportState(model)
            .background {
                Color.clear.alert(
                    "Export a protected journal?",
                    isPresented: Binding(get: { asked != nil }, set: { if !$0 { asked = nil } }), presenting: asked
                ) { path in
                    Button("Export") { export(path, confirmed: true) }
                    Button("Cancel", role: .cancel) {}
                } message: { _ in
                    Text(
                        "The PDF is not encrypted. Everybody who gets the file can read the entries and see their photos."
                    )
                }
            }
    }

    private func export(_ path: String, confirmed: Bool) {
        let request = JournalExportRequest(
            journal: path, theme: appearance.surface(colorScheme, contrast), confirmed: confirmed)
        Task {
            let exports = TemporaryExports()
            let file = try? await exports.make(named: JournalExportModel.fileName(of: path)) { url in
                guard
                    await model.export(request, of: session, host: host, to: url)
                else { throw CancellationError() }
            }
            if let file {
                anchor.share(file, from: exports)
            } else if model.failure == nil {
                model.failure = JournalExportModel.message(PreviewExportError.printFailed)
            }
        }
    }
}
