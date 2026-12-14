import AppKit
import QuickLookUI
import SharedUI
import SwiftUI
import VaultKit

/// What a click on an attachment does: images and PDFs are shown in the window, a diagram source is opened in the
/// editor, everything else is opened by the system (docs/05).
@MainActor
enum AttachmentOpener {
    static func open(_ path: String, in session: VaultSession) {
        guard let item = session.root.item(at: path), item.isAttachment else { return }
        session.select(path)
        // A diagram source opens in the editor like a note.
        if item.isDiagram { return }
        if !item.attachmentKind.hasPreview { openInSystem(path, in: session) }
    }

    static func openInSystem(_ path: String, in session: VaultSession) {
        guard let url = try? session.vault.url(for: path) else { return }
        NSWorkspace.shared.open(url)
    }

    static func showInFinder(_ path: String, in session: VaultSession) {
        guard let url = try? session.vault.url(for: path) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
}

/// Middle column while an attachment is open: its name and actions above the Quick Look preview.
struct AttachmentView: View {
    let session: VaultSession
    let path: String

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                if session.openNote != nil {
                    Button {
                        session.closeAttachment()
                    } label: {
                        Label("Back to Note", systemImage: "doc.text")
                    }
                }
                Text(VaultPath.name(of: path)).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                Button {
                    AttachmentOpener.openInSystem(path, in: session)
                } label: {
                    Label("Open in Default App", systemImage: "arrow.up.forward.app")
                }
                Button {
                    AttachmentOpener.showInFinder(path, in: session)
                } label: {
                    Label("Show in Finder", systemImage: "folder")
                }
            }
            .labelStyle(.titleAndIcon)
            .buttonStyle(.borderless)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            Divider()
            if let url = try? session.vault.url(for: path), FileManager.default.fileExists(atPath: url.path) {
                QuickLookPreview(url: url).id(url)
            } else {
                ContentUnavailableView(
                    "The attachment is no longer available.", systemImage: "exclamationmark.triangle")
            }
        }
    }
}

/// `QLPreviewView` (Quick Look) for one file.
private struct QuickLookPreview: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> QLPreviewView {
        let view = QLPreviewView(frame: .zero, style: .normal) ?? QLPreviewView()
        view.autostarts = true
        view.previewItem = url as NSURL
        return view
    }

    func updateNSView(_ view: QLPreviewView, context: Context) {
        if (view.previewItem as? NSURL) as URL? != url { view.previewItem = url as NSURL }
    }

    static func dismantleNSView(_ view: QLPreviewView, coordinator: ()) {
        view.close()
    }
}
