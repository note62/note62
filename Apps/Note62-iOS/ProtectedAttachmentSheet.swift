import IconKit
import LockKit
import PDFKit
import SharedUI
import SwiftUI
import UIKit
import VaultKit

/// A protected attachment (docs/16), decrypted in memory only: an image or a PDF drawn from the bytes. There is no
/// file for Quick Look, so nothing readable is written, and a locked session shows a placeholder. Other files are
/// not opened.
struct ProtectedAttachmentSheet: View {
    let session: VaultSession
    let path: String

    @Environment(\.dismiss) private var dismiss
    @State private var attachment: ShownProtectedAttachment

    private struct LoadKey: Equatable {
        let state: VaultLockState
        let journals: Int
        /// The file was replaced while it was shown (a synchronization): the content is read again.
        let generation: Int
    }

    init(session: VaultSession, path: String) {
        self.session = session
        self.path = path
        _attachment = State(initialValue: ShownProtectedAttachment(session: session, path: path))
    }

    private var name: String { LockedAttachment.plainName(of: VaultPath.name(of: path)) ?? VaultPath.name(of: path) }

    var body: some View {
        NavigationStack {
            Group {
                switch attachment.content {
                case nil where attachment.isGone:
                    ContentUnavailableView("The attachment is no longer here.", icon: .alert)
                case nil:
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                case .data(let data)?:
                    shown(data)
                case .locked?:
                    ContentUnavailableView("Unlock the notes to see this attachment.", icon: .lock)
                case .failed?:
                    ContentUnavailableView("The attachment cannot be read.", icon: .alert)
                }
            }
            .navigationTitle(name)
            .flatBar()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                FlatToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .flatSheet()
        .presentationSizing(.page)
        // A lock of the session drops the bytes at once; a replaced file is read again.
        .task(
            id: LoadKey(
                state: session.locks.state, journals: session.locks.journalRevision,
                generation: attachment.generation)
        ) {
            await attachment.load()
        }
        .onDisappear { attachment.stop() }
    }

    @ViewBuilder
    private func shown(_ data: Data) -> some View {
        switch AttachmentKind(fileName: path) {
        case .image, .pdf:
            if let document = ProtectedDocumentView.document(of: data, kind: AttachmentKind(fileName: path)) {
                ProtectedDocumentView(document: document)
            } else {
                ContentUnavailableView("The attachment cannot be read.", icon: .alert)
            }
        default:
            ContentUnavailableView(
                "This kind of protected file cannot be shown inside Note62. Remove the protection to open it in another app.",
                icon: .lock)
        }
    }
}

/// `PDFView` over a document held in memory; a picture is its only page, so it can be zoomed like a PDF.
private struct ProtectedDocumentView: UIViewRepresentable {
    let document: PDFDocument

    static func document(of data: Data, kind: AttachmentKind) -> PDFDocument? {
        if kind == .pdf { return PDFDocument(data: data) }
        guard let image = UIImage(data: data), let page = PDFPage(image: image) else { return nil }
        let document = PDFDocument()
        document.insert(page, at: 0)
        return document
    }

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.document = document
        return view
    }

    func updateUIView(_ view: PDFView, context: Context) {
        if view.document !== document { view.document = document }
    }
}
