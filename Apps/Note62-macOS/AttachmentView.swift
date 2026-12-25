import AppKit
import LockKit
import PDFKit
import QuickLookUI
import SharedUI
import SwiftUI
import ThemeKit
import VaultKit

/// What a click on an attachment does: images and PDFs are shown in the window, a diagram source is opened in the
/// editor, everything else is opened by the system (docs/05).
@MainActor
enum AttachmentOpener {
    static func open(_ path: String, in session: VaultSession) {
        guard let item = session.root.item(at: path), item.isAttachment else { return }
        session.select(path)
        // A diagram source opens in the editor like a note.
        if item.isDiagram || item.isCSV || item.isDataFile { return }
        if !item.attachmentKind.hasPreview { openInSystem(path, in: session) }
    }

    static func openInSystem(_ path: String, in session: VaultSession) {
        // A protected attachment is never written out readable: there is no file to hand to another app.
        guard session.root.item(at: path)?.isProtectedAttachment != true else { return }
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
    @Environment(\.chrome) private var chrome
    @Environment(\.printFile) private var printFile
    let session: VaultSession
    let path: String

    private var isProtected: Bool { session.root.item(at: path)?.isProtectedAttachment == true }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                if session.openNote != nil {
                    Button {
                        session.closeAttachment()
                    } label: {
                        Label("Back to Note", icon: .note)
                    }
                }
                Text(LockedAttachment.plainName(of: VaultPath.name(of: path)) ?? VaultPath.name(of: path))
                    .fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                if isProtected { AppIconView(.lock).foregroundStyle(.secondary) }
                Spacer(minLength: 0)
                if !isProtected {
                    Button {
                        AttachmentOpener.openInSystem(path, in: session)
                    } label: {
                        Label("Open in Default App", icon: .openExternal)
                    }
                }
                Button {
                    AttachmentOpener.showInFinder(path, in: session)
                } label: {
                    Label("Show in Finder", icon: .folder)
                }
                if PrintableFile(path: path) != nil {
                    Button {
                        printFile?.run(path)
                    } label: {
                        Label("Print…", icon: .printer)
                    }
                    .disabled(!session.canPrintFile(path))
                }
            }
            .labelStyle(.titleAndIcon)
            .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            ThinDivider(palette: chrome)
            if isProtected {
                ProtectedAttachmentPreview(session: session, path: path)
            } else if let url = try? session.vault.url(for: path), FileManager.default.fileExists(atPath: url.path) {
                QuickLookPreview(url: url).id(url)
            } else {
                ContentUnavailableView(
                    "The attachment is no longer available.", icon: .alert)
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

/// A protected attachment, decrypted in memory only: an image or a PDF view over the bytes. There is no file for
/// Quick Look, so nothing readable is written to the disk, and a locked session shows a placeholder.
private struct ProtectedAttachmentPreview: View {
    let session: VaultSession
    let path: String

    @State private var content: ProtectedAttachmentContent?

    private struct LoadKey: Equatable {
        let state: VaultLockState
        let path: String
        /// The file was replaced while it was shown (a synchronization): the content is read again.
        let generation: Int
    }

    var body: some View {
        Group {
            switch content {
            case nil:
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            case .data(let data)?:
                if let view = ProtectedContentView(data: data, kind: AttachmentKind(fileName: path)) {
                    view
                } else {
                    ContentUnavailableView(
                        "This kind of protected file cannot be shown inside Note62. Remove the protection to open it in another app.",
                        icon: .lock)
                }
            case .locked?:
                ContentUnavailableView(
                    "Unlock the notes to see this attachment.", icon: .lock)
            case .failed?:
                ContentUnavailableView(
                    "The attachment cannot be read.", icon: .alert)
            }
        }
        // Reloaded when the session locks or unlocks, when another attachment is selected (the view is reused) and when
        // the file is replaced (`attachmentGeneration`);
        // a locked session drops the bytes at once.
        .task(id: LoadKey(state: session.locks.state, path: path, generation: session.attachmentGeneration)) {
            content = nil
            let loaded = await session.protectedAttachmentContent(at: path)
            // A load of an attachment that was deselected meanwhile must not replace the current one.
            guard !Task.isCancelled else { return }
            content = loaded
        }
        .onDisappear { content = nil }
    }
}

/// An image or a PDF over decrypted bytes; `nil` for other kinds.
private struct ProtectedContentView: NSViewRepresentable {
    let data: Data
    let kind: AttachmentKind

    init?(data: Data, kind: AttachmentKind) {
        guard kind == .image || kind == .pdf else { return nil }
        self.data = data
        self.kind = kind
    }

    func makeNSView(context: Context) -> NSView {
        switch kind {
        case .pdf:
            let view = PDFView()
            view.autoScales = true
            view.document = PDFDocument(data: data)
            return view
        default:
            let view = NSImageView()
            view.imageScaling = .scaleProportionallyUpOrDown
            view.image = NSImage(data: data)
            return view
        }
    }

    func updateNSView(_ view: NSView, context: Context) {
        // The view is reused for the next attachment: it must show the new bytes, not the first ones.
        if let view = view as? PDFView {
            view.document = PDFDocument(data: data)
        } else if let view = view as? NSImageView {
            view.image = NSImage(data: data)
        }
    }
}
