import LockKit
import PreviewKit
import SharedUI
import SwiftUI
import ThemeKit
import UIKit
import VaultKit

// "Print…" of a file of the vault on the iPhone and iPad (#1098, docs/04): a PDF, an image or a diagram file, from
// its long-press menu. A protected one is asked about first (docs/16). The questions are UIKit alerts, so that they
// come up over a sheet too.

/// Prints a file of the vault, for the menus of the views of a window.
struct PrintFileAction: Sendable {
    var run: @MainActor @Sendable (String) -> Void
}

extension EnvironmentValues {
    @Entry var printFile: PrintFileAction?
}

/// "Print…" in the menu of a file: only for a file that can be printed, disabled while a protected one is locked.
struct PrintFileButton: View {
    let session: VaultSession
    let path: String
    @Environment(\.printFile) private var printFile

    var body: some View {
        if PrintableFile(path: path) != nil {
            Button {
                printFile?.run(path)
            } label: {
                Label("Print…", icon: .printer)
            }
            .disabled(!session.canPrintFile(path))
        }
    }
}

/// One print of a file at a time of a window.
@MainActor
final class FilePrintModel {
    let anchor = ViewAnchor()
    private var isBusy = false

    func print(_ path: String, session: VaultSession, host: PreviewHost, theme: ActiveTheme) {
        guard !isBusy, session.canPrintFile(path) else { return }
        isBusy = true
        Task {
            defer { isBusy = false }
            if session.printNeedsConfirmation(path), await !confirmed() { return }
            await run(path, session: session, host: host, theme: theme)
        }
    }

    private func run(_ path: String, session: VaultSession, host: PreviewHost, theme: ActiveTheme) async {
        let title = LockedAttachment.plainName(of: VaultPath.name(of: path)) ?? VaultPath.name(of: path)
        switch await session.printableContent(at: path) {
        case .content(.pdf(let data)), .content(.image(let data)):
            guard UIPrintInteractionController.canPrint(data) else {
                return fail(String(localized: "This file cannot be printed."))
            }
            present(title: title) { $0.printingItem = data }
        case .content(.page(let markdown, let notePath)):
            guard let exporter = host.makeExporter(session: session, note: notePath, text: markdown, theme: theme)
            else { return fail(String(localized: "This file cannot be printed.")) }
            do {
                try await exporter.loadForPrinting(text: markdown, notePath: notePath)
            } catch {
                return fail(error.localizedDescription)
            }
            // The exporter owns the page that is printed: it lives until the panel closes.
            present(title: title, keeping: exporter) { $0.printFormatter = exporter.printFormatter() }
        case .locked:
            fail(String(localized: "Unlock the notes to print this file."))
        case .passwordProtected:
            fail(String(localized: "A PDF with a password cannot be printed from Note62. Open it in another app."))
        case .failed:
            fail(String(localized: "The file could not be read."))
        }
    }

    private func present(
        title: String, keeping owner: AnyObject? = nil, content: (UIPrintInteractionController) -> Void
    ) {
        guard UIPrintInteractionController.isPrintingAvailable, let view = anchor.presenter?.view else {
            return fail(String(localized: "This file cannot be printed."))
        }
        let panel = UIPrintInteractionController.shared
        let info = UIPrintInfo(dictionary: nil)
        info.jobName = title
        info.outputType = .general
        panel.printInfo = info
        // The panel is shared: what an earlier print left in it must go.
        panel.printFormatter = nil
        panel.printingItem = nil
        content(panel)
        let done: UIPrintInteractionController.CompletionHandler = { _, _, _ in withExtendedLifetime(owner) {} }
        if UIDevice.current.userInterfaceIdiom == .pad {
            let rect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
            panel.present(from: rect, in: view, animated: true, completionHandler: done)
        } else {
            panel.present(animated: true, completionHandler: done)
        }
    }

    private func confirmed() async -> Bool {
        guard let presenter = anchor.presenter else { return false }
        return await withCheckedContinuation { continuation in
            let alert = UIAlertController(
                title: String(localized: "Print a protected file?"),
                message: String(localized: "The printed copy is not protected."), preferredStyle: .alert)
            alert.addAction(
                UIAlertAction(title: String(localized: "Cancel"), style: .cancel) { _ in
                    continuation.resume(returning: false)
                })
            alert.addAction(
                UIAlertAction(title: String(localized: "Print"), style: .default) { _ in
                    continuation.resume(returning: true)
                })
            presenter.present(alert, animated: true)
        }
    }

    private func fail(_ message: String) {
        let alert = UIAlertController(
            title: String(localized: "The file could not be printed"), message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: String(localized: "OK"), style: .cancel))
        anchor.presenter?.present(alert, animated: true)
    }
}

/// Puts ``PrintFileAction`` into the environment of a window.
struct FilePrintSupport: ViewModifier {
    let session: VaultSession
    let host: PreviewHost
    @Environment(AppearanceModel.self) private var appearance
    @State private var model = FilePrintModel()

    func body(content: Content) -> some View {
        content
            .background { ViewAnchorReader(anchor: model.anchor) }
            .environment(
                \.printFile,
                PrintFileAction { path in
                    model.print(path, session: session, host: host, theme: appearance.printing())
                })
    }
}
