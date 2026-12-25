import Foundation
import LockKit
import PDFKit
import VaultKit

/// What both apps share about printing a file of the vault (#1098, docs/04): which files offer it and what goes to
/// the printer. The confirmation and the print panel belong to the apps.
public enum PrintableFile: Sendable, Equatable {
    case pdf
    case image
    case diagram(DiagramFile)

    /// What the file at `path` is by its name (a protected one by its plain name); `nil` when it is not printed.
    public init?(path: String) {
        let stored = VaultPath.name(of: path)
        let name = LockedAttachment.plainName(of: stored) ?? stored
        if let language = DiagramFile(fileName: name) {
            self = .diagram(language)
            return
        }
        switch AttachmentKind(fileName: name) {
        case .pdf: self = .pdf
        case .image: self = .image
        case .other: return nil
        }
    }
}

/// The bytes or the page a print panel gets.
public enum PrintableContent: Sendable, Equatable {
    case pdf(Data)
    case image(Data)
    /// A page the preview draws and that is printed like a note: a diagram file, and an SVG image (iOS has no
    /// image type for it).
    case page(markdown: String, notePath: String)
}

public enum PrintableLoad: Sendable, Equatable {
    case content(PrintableContent)
    /// A protected file and the notes are locked.
    case locked
    case passwordProtected
    case failed
}

extension VaultSession {
    /// The file the Mac window shows when it can be printed: the shown attachment, or the diagram file in the editor.
    public var shownPrintablePath: String? {
        guard externalFile == nil, taskView == nil, openView == nil else { return nil }
        guard let path = openAttachmentPath ?? openNote?.path, canPrintFile(path) else { return nil }
        return path
    }

    /// Whether "Print…" is offered for the file at `path`. A protected one only while the notes are unlocked
    /// (docs/16).
    public func canPrintFile(_ path: String) -> Bool {
        guard let item = root.item(at: path), item.isAttachment, PrintableFile(path: path) != nil else { return false }
        return !item.isProtectedAttachment || locks.state == .unlocked
    }

    /// A protected file is printed only after the person confirmed that the paper is not protected (docs/16).
    public func printNeedsConfirmation(_ path: String) -> Bool {
        LockedAttachment.isProtected(VaultPath.name(of: path))
    }

    /// What to print for the file at `path`, read now. A protected file is decrypted in memory only and nothing is
    /// written to disk; call this after the confirmation, so that a session locked meanwhile gives nothing.
    public func printableContent(at path: String) async -> PrintableLoad {
        guard let file = PrintableFile(path: path), root.item(at: path)?.isAttachment == true else { return .failed }
        let protected = printNeedsConfirmation(path)
        let plainPath = LockedAttachment.plainPath(of: path) ?? path
        let name = VaultPath.name(of: plainPath)

        // The page reads the image itself, a protected one through the loader of the preview.
        if file == .image, (name as NSString).pathExtension.lowercased() == "svg" {
            if protected, locks.currentSession == nil { return .locked }
            let safe = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
            let encoded = name.addingPercentEncoding(withAllowedCharacters: safe) ?? name
            return .content(.page(markdown: "![](<\(encoded)>)\n", notePath: plainPath))
        }
        // The editor may hold changes that are not saved yet.
        if case .diagram(let language) = file, let note = openNote, note.path == path {
            return .content(.page(markdown: language.previewMarkdown(for: note.text), notePath: plainPath))
        }

        let data: Data
        if protected {
            switch await protectedAttachmentContent(at: path) {
            case .data(let bytes): data = bytes
            case .locked: return .locked
            case .failed: return .failed
            }
        } else {
            guard let url = try? vault.url(for: path),
                let bytes = await OffMain.job({ try? Data(contentsOf: url) }).value
            else { return .failed }
            data = bytes
        }

        switch file {
        case .image:
            return .content(.image(data))
        case .pdf:
            guard let document = PDFDocument(data: data) else { return .failed }
            return document.isLocked ? .passwordProtected : .content(.pdf(data))
        case .diagram(let language):
            guard let source = String(data: data, encoding: .utf8) else { return .failed }
            return .content(.page(markdown: language.previewMarkdown(for: source), notePath: plainPath))
        }
    }
}
