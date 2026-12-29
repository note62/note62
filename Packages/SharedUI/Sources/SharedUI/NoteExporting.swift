import Foundation
import MarkdownKit
import PreviewKit
import UniformTypeIdentifiers
import VaultKit

/// What both apps share about exporting the open note (docs/04): whether it is offered, the formats, the names of
/// the files and writing them. The dialogs, the share sheet and the print panel belong to the apps.
public enum NoteExportRules {
    /// Only a Markdown note can be exported, printed or shared, and never a locked one (docs/16: no copy of plain
    /// text by accident).
    public static func isOffered(path: String, isPlainText: Bool) -> Bool {
        !isPlainText && !LockedNoteName.isLocked(VaultPath.name(of: path))
    }
}

extension VaultSession {
    /// The open note when the Mac window shows it and it can be exported or printed (``NoteExportRules``). An
    /// attachment, a view, a list of tasks or a file from outside covers the note: the person does not see it.
    public var exportableNote: OpenNote? {
        guard !showsNonNote, let note = openNote,
            NoteExportRules.isOffered(path: note.path, isPlainText: note.isPlainText)
        else { return nil }
        return note
    }
}

/// The formats a note is exported to.
public enum NoteExportFormat: CaseIterable, Sendable {
    case html
    case pdf
    case docx

    /// The format of a file name extension (`pdf` for any that is not `html` or `docx`).
    public init(fileExtension: String) {
        switch fileExtension.lowercased() {
        case "html": self = .html
        case "docx": self = .docx
        default: self = .pdf
        }
    }

    public var contentType: UTType {
        switch self {
        case .html: .html
        case .pdf: .pdf
        case .docx: UTType(filenameExtension: "docx") ?? .data
        }
    }

    public var fileExtension: String {
        switch self {
        case .html: "html"
        case .pdf: "pdf"
        case .docx: "docx"
        }
    }

    /// The name of the note without the folder and the extension.
    public static func noteTitle(_ path: String) -> String {
        ((path as NSString).lastPathComponent as NSString).deletingPathExtension
    }

    /// The default name of the exported file.
    public func fileName(for path: String) -> String {
        Self.noteTitle(path) + "." + fileExtension
    }

    /// Renders the note in `exporter` and writes it to `url`. The text is the one in the editor, unsaved too.
    @MainActor
    public func write(of note: OpenNote, to url: URL, using exporter: PreviewExporter) async throws {
        try await write(text: note.text, path: note.path, to: url, using: exporter)
    }

    @MainActor
    public func write(text: String, path: String, to url: URL, using exporter: PreviewExporter) async throws {
        try await exporter.load(text: text, notePath: path, forPaper: self == .pdf)
        let title = Self.noteTitle(path)
        switch self {
        case .html:
            let html = try await exporter.html(title: title)
            try Data(html.utf8).write(to: url, options: .atomic)
        case .pdf:
            try await exporter.writePDF(to: url, title: title)
        case .docx:
            // the title of the document is the `title` of the frontmatter, else the name of the note
            let named = MarkdownDocument(text).frontmatter?.title?.trimmingCharacters(in: .whitespacesAndNewlines)
            let documentTitle = named.flatMap { $0.isEmpty ? nil : $0 } ?? title
            try await exporter.docx(title: documentTitle).write(to: url, options: .atomic)
        }
    }
}

/// Temporary copies for the share sheet: each in a folder of its own (two exports of one note do not meet), with
/// file protection, deleted when the sheet closes; what was left behind is deleted at the next launch.
public struct TemporaryExports: Sendable {
    public let root: URL

    public init(
        root: URL = FileManager.default.temporaryDirectory.appendingPathComponent("note62-export", isDirectory: true)
    ) {
        self.root = root
    }

    /// A file name a share target takes: no path separators or characters other systems refuse, no leading dot,
    /// at most 255 bytes, never empty.
    public static func safeName(_ name: String) -> String {
        let forbidden: Set<Character> = ["/", "\\", ":", "*", "?", "\"", "<", ">", "|"]
        let cleaned = String(
            name.map { character in
                forbidden.contains(character) || character.unicodeScalars.contains { $0.value < 32 || $0.value == 127 }
                    ? "-" : character
            })
        let ns = cleaned as NSString
        let suffix = ns.pathExtension.isEmpty ? "" : "." + ns.pathExtension
        var base = (ns.deletingPathExtension).trimmingCharacters(in: .whitespaces)
        while base.hasPrefix(".") { base.removeFirst() }
        while base.utf8.count + suffix.utf8.count > 255, !base.isEmpty { base.removeLast() }
        return (base.isEmpty ? "note" : base) + suffix
    }

    /// The file `name` written by `write` into a new folder. A failed write leaves nothing behind.
    @MainActor
    public func make(named name: String, write: (URL) async throws -> Void) async throws -> URL {
        let manager = FileManager.default
        let folder = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        // Data protection is a thing of iOS; a Mac volume may refuse the attribute ("Invalid argument").
        #if os(iOS)
        let protection: [FileAttributeKey: Any] = [.protectionKey: FileProtectionType.complete]
        #else
        let protection: [FileAttributeKey: Any] = [:]
        #endif
        try manager.createDirectory(at: folder, withIntermediateDirectories: true, attributes: protection)
        let file = folder.appendingPathComponent(Self.safeName(name))
        do {
            try await write(file)
            if !protection.isEmpty { try manager.setAttributes(protection, ofItemAtPath: file.path) }
        } catch {
            try? manager.removeItem(at: folder)
            throw error
        }
        return file
    }

    /// The share sheet closed (the file was taken or not): the file and its folder go.
    public func remove(_ file: URL) {
        let folder = file.deletingLastPathComponent()
        guard folder.deletingLastPathComponent().standardizedFileURL == root.standardizedFileURL else { return }
        try? FileManager.default.removeItem(at: folder)
    }

    /// What an earlier run left behind (the app ended with the sheet open).
    public func removeLeftovers() {
        try? FileManager.default.removeItem(at: root)
    }
}
