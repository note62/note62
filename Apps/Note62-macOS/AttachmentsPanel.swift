import AppKit
import EditorKit
import ImageIO
import PDFKit
import SharedUI
import SwiftUI
import TasksKit
import VaultKit

/// The Attachments tab (docs/09): the files the note links to or embeds, and its diagrams and formulas, grouped by kind.
/// A row is only an icon and a name; the picture of an image or the first page of a PDF is in a floating window that
/// comes up when the mouse rests on the row.
struct AttachmentsPanel: View {
    let session: VaultSession
    let mode: ViewMode
    let host: PreviewHost
    @State private var references = NoteReferences()
    @Environment(\.chrome) private var chrome

    var body: some View {
        VStack(spacing: 0) {
            PanelHeader(title: "Attachments") {
                if session.openNote != nil, !session.showsNonNote, !references.attachments.isEmpty {
                    Text(verbatim: CountText.number(references.attachments.count)).chromeFont(11)
                        .foregroundStyle(chrome.muted)
                }
            }
            if session.openNote == nil || session.showsNonNote {
                PanelNoNote(session: session).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if references.attachments.isEmpty {
                PanelEmpty(
                    symbol: .attachment, title: "No attachments",
                    text: "Images, PDFs, other files and diagrams of the note show up here.")
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(AttachmentGroup.allCases, id: \.self) { group in
                            let items = references.attachments(in: group)
                            if !items.isEmpty { section(group, items) }
                        }
                    }
                    .padding(.bottom, 8)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .loadingNoteReferences(of: session, into: $references)
    }

    private func section(_ group: AttachmentGroup, _ items: [NoteAttachment]) -> some View {
        PanelSection(id: "attachments.\(group)", title: group.title, count: items.count) {
            ForEach(items) { item in
                AttachmentRow(item: item, session: session) { line in
                    revealInNote(line: EditorLine(line), session: session, mode: mode, host: host)
                }
            }
        }
    }
}

extension AttachmentGroup {
    var title: LocalizedStringKey {
        switch self {
        case .image: "Images"
        case .pdf: "PDF"
        case .diagram: "Diagrams"
        case .formula: "Formulas"
        case .other: "Other files"
        }
    }

    var icon: AppIcon {
        switch self {
        case .image: .photo
        case .pdf: .file
        case .diagram: .diagram
        case .formula: .math
        case .other: .file
        }
    }
}

/// A row of an attachment. A click opens it (a diagram of the text: goes to its block), ⌥-click and the menu go to
/// the place in the note, a missing file is marked.
private struct AttachmentRow: View {
    let item: NoteAttachment
    let session: VaultSession
    let reveal: (Int) -> Void
    @State private var previewing = false
    @State private var hoverTask: Task<Void, Never>?

    private var title: String {
        guard let number = item.blockNumber else { return item.name }
        if item.isFormulaBlock { return String(localized: "Formula \(number)") }
        return String(localized: "Diagram \(number)")
    }

    private var goToTitle: LocalizedStringKey {
        item.isFormulaBlock
            ? "Go to Formula in Note" : item.isDiagramBlock ? "Go to Diagram in Note" : "Go to Link in Note"
    }

    private var detail: String? {
        if item.isFormulaBlock { return item.name.isEmpty ? nil : item.name }
        guard item.isDiagramBlock, let kind = item.blockKindName else { return nil }
        return item.name.isEmpty ? kind : "\(kind) · \(item.name)"
    }

    private var previewURL: URL? {
        guard item.group == .image || item.group == .pdf, let path = item.path,
            session.root.item(at: path)?.isProtectedAttachment != true,
            case .file(let url) = session.attachmentOpening(for: path)
        else { return nil }
        return url
    }

    var body: some View {
        Button {
            if optionIsDown || item.isBlock { reveal(item.line) } else { session.open(item) }
        } label: {
            PanelLinkRow(
                icon: item.group.icon, title: title, detail: detail, count: item.count, isBroken: item.isMissing)
        }
        .buttonStyle(.plain)
        .help(
            item.isMissing
                ? String(localized: "The file does not exist. ⌥-click goes to the link in the note.") : ""
        )
        .accessibilityLabel(
            Text(verbatim: item.isMissing ? String(localized: "\(title), the file does not exist") : title)
        )
        .contextMenu {
            if !item.isBlock && !item.isMissing {
                Button("Open") { session.open(item) }
                if let path = item.path {
                    Button("Show in Finder") { AttachmentOpener.showInFinder(path, in: session) }
                    PrintFileButton(session: session, path: path)
                }
            }
            Button(goToTitle) { reveal(item.line) }
        }
        .onHover(perform: hover)
        .onDisappear {
            hoverTask?.cancel()
            previewing = false
        }
        .popover(isPresented: $previewing, arrowEdge: .leading) {
            if let url = previewURL {
                AttachmentThumbnail(url: url, isPDF: item.group == .pdf).solidPopover()
            }
        }
    }

    /// The window comes up when the mouse has rested on the row for a moment, and goes when it leaves.
    private func hover(_ inside: Bool) {
        hoverTask?.cancel()
        guard inside, previewURL != nil else {
            previewing = false
            return
        }
        hoverTask = Task {
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            previewing = true
        }
    }
}

/// The picture of an image, or the first page of a PDF, as large as the floating window allows.
private struct AttachmentThumbnail: View {
    let url: URL
    let isPDF: Bool
    @State private var image: NSImage?
    @State private var failed = false
    @Environment(\.chrome) private var chrome

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().scaledToFit()
                    .frame(maxWidth: 320, maxHeight: 320)
            } else if failed {
                Text("No preview").chromeFont(12).foregroundStyle(chrome.muted).frame(width: 160, height: 60)
            } else {
                ProgressView().controlSize(.small).frame(width: 160, height: 60)
            }
        }
        .padding(8)
        .task(id: url) { await load() }
    }

    private func load() async {
        let isPDF = isPDF
        let picture = await Task.detached(priority: .utility) { Self.picture(of: url, isPDF: isPDF) }.value
        guard !Task.isCancelled else { return }
        image = picture.map {
            NSImage(
                cgImage: $0.image,
                size: NSSize(width: $0.image.width / $0.divisor, height: $0.image.height / $0.divisor))
        }
        failed = image == nil
    }

    /// Reads the file off the main thread: the first page of a PDF, or a thumbnail of an image.
    /// `divisor` 2: a thumbnail of 640 px is drawn at retina scale; a vector image (SVG) is drawn at its own size.
    private nonisolated static func picture(of url: URL, isPDF: Bool) -> (image: CGImage, divisor: Int)? {
        if isPDF {
            let page = PDFDocument(url: url)?.page(at: 0)
            let found = page?.thumbnail(of: CGSize(width: 640, height: 640), for: .cropBox)
                .cgImage(forProposedRect: nil, context: nil, hints: nil)
            return found.map { ($0, 2) }
        }
        if let source = CGImageSourceCreateWithURL(url as CFURL, nil) {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 640,
            ]
            if let found = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) { return (found, 2) }
        }
        // What ImageIO cannot read (an SVG).
        let drawn = NSImage(contentsOf: url)?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        return drawn.map { ($0, 1) }
    }
}
