import PreviewKit
import SharedUI
import SwiftUI
import ThemeKit
import UIKit
import VaultKit

// Export, print and share of the open note (docs/04, docs/09). The files are made by `PreviewExporter` as on the
// Mac; here are the share sheet, the print panel and the menu items.

/// What the menu of the note offers.
enum NoteExportAction {
    case share
    case export(NoteExportFormat)
    case print
}

/// The view the share sheet and the print panel are anchored to (an iPad popover without one crashes).
@MainActor
final class ViewAnchor {
    weak var view: UIView?

    /// The top right corner of the view, where the menu of the note is.
    var rect: CGRect {
        guard let view else { return .zero }
        return CGRect(x: view.bounds.maxX - 44, y: view.bounds.minY, width: 44, height: 1)
    }

    /// What is on top in the window of the view (a sheet may be open).
    var presenter: UIViewController? {
        var controller = view?.window?.rootViewController
        while let presented = controller?.presentedViewController, !presented.isBeingDismissed {
            controller = presented
        }
        return controller
    }

    /// Offers `file` in the share sheet; when it closes, also when it was cancelled, the file goes.
    func share(_ file: URL, from exports: TemporaryExports) {
        guard let view, let presenter else {
            exports.remove(file)
            return
        }
        let sheet = UIActivityViewController(activityItems: [file], applicationActivities: nil)
        sheet.completionWithItemsHandler = { _, _, _, _ in exports.remove(file) }
        sheet.popoverPresentationController?.sourceView = view
        sheet.popoverPresentationController?.sourceRect = rect
        presenter.present(sheet, animated: true)
    }
}

struct ViewAnchorReader: UIViewRepresentable {
    let anchor: ViewAnchor

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        anchor.view = view
        return view
    }

    func updateUIView(_ view: UIView, context: Context) { anchor.view = view }
}

/// One export, print or share at a time of the note column.
@MainActor
@Observable
final class NoteExportModel {
    private(set) var isBusy = false
    var failure: String?
    @ObservationIgnored let anchor = ViewAnchor()
    @ObservationIgnored private let exports = TemporaryExports()

    /// The text is the one in the editor, with unsaved changes too. `surface` is the theme of the note surface
    /// (HTML, PDF), `printing` the light one of paper (Word, print), as on the Mac.
    func run(
        _ action: NoteExportAction, session: VaultSession, host: PreviewHost,
        surface: ActiveTheme, printing: ActiveTheme
    ) {
        guard !isBusy, let note = session.openNote,
            NoteExportRules.isOffered(path: note.path, isPlainText: note.isPlainText)
        else { return }
        let text = note.text
        let path = note.path
        isBusy = true
        Task {
            defer { isBusy = false }
            do {
                switch action {
                case .share:
                    let file = try await exports.make(named: VaultPath.name(of: path)) { url in
                        try Data(text.utf8).write(to: url, options: .atomic)
                    }
                    share(file)
                case .export(let format):
                    let theme = format == .docx ? printing : surface
                    guard let exporter = host.makeExporter(session: session, note: path, text: text, theme: theme)
                    else { throw PreviewExportError.noContent }
                    let file = try await exports.make(named: format.fileName(for: path)) { url in
                        try await format.write(text: text, path: path, to: url, using: exporter)
                    }
                    share(file)
                case .print:
                    guard let exporter = host.makeExporter(session: session, note: path, text: text, theme: printing)
                    else { throw PreviewExportError.noContent }
                    try await exporter.loadForPrinting(text: text, notePath: path)
                    try present(printing: exporter, title: NoteExportFormat.noteTitle(path))
                }
            } catch {
                failure =
                    (error as? PreviewExportError) == .printFailed
                    ? String(localized: "The file could not be written.") : error.localizedDescription
            }
        }
    }

    private func share(_ file: URL) { anchor.share(file, from: exports) }

    private func present(printing exporter: PreviewExporter, title: String) throws {
        guard UIPrintInteractionController.isPrintingAvailable, let view = anchor.view, view.window != nil else {
            throw PreviewExportError.printFailed
        }
        let panel = UIPrintInteractionController.shared
        let info = UIPrintInfo(dictionary: nil)
        info.jobName = title
        info.outputType = .general
        panel.printInfo = info
        panel.printFormatter = exporter.printFormatter()
        // The exporter owns the page that is printed: it lives until the panel closes.
        let done: UIPrintInteractionController.CompletionHandler = { _, _, _ in withExtendedLifetime(exporter) {} }
        if UIDevice.current.userInterfaceIdiom == .pad {
            panel.present(from: anchor.rect, in: view, animated: true, completionHandler: done)
        } else {
            panel.present(animated: true, completionHandler: done)
        }
    }
}

/// The items of the menu of the open note.
struct NoteExportItems: View {
    let run: (NoteExportAction) -> Void

    var body: some View {
        Button {
            run(.share)
        } label: {
            Label("Share…", icon: .share)
        }
        Button {
            run(.export(.pdf))
        } label: {
            Label("Export as PDF…", icon: .file)
        }
        Button {
            run(.export(.html))
        } label: {
            Label("Export as HTML…", icon: .fileCode)
        }
        Button {
            run(.export(.docx))
        } label: {
            Label("Export as Word…", icon: .note)
        }
        Button {
            run(.print)
        } label: {
            Label("Print…", icon: .printer)
        }
    }
}

extension View {
    /// The anchor, the progress and the error of the export.
    func noteExport(_ model: NoteExportModel) -> some View {
        background { ViewAnchorReader(anchor: model.anchor) }
            .overlay {
                if model.isBusy {
                    ProgressView()
                        .accessibilityLabel(Text("Preparing the file"))
                }
            }
            .alert(
                "The note could not be exported",
                isPresented: Binding(get: { model.failure != nil }, set: { if !$0 { model.failure = nil } })
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(model.failure ?? "")
            }
    }
}
