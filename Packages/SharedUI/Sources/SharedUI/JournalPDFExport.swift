import Foundation
import PreviewKit
import VaultKit

/// Why entries of a journal were not exported.
public enum JournalPDFError: Error, Equatable {
    case noEntries
    /// The name of the file is not one of a journal entry (`JournalEntryName`).
    case notAnEntry(String)
    /// An encrypted entry: a protected journal is exported only through its lock and a confirmation (ADR 0015).
    case protectedEntry(String)
    case unreadable(String)
    /// The journal closed before the file was complete.
    case journalClosed
}

/// What goes into the PDF of a journal.
public struct JournalPDFContent {
    public let title: String
    /// The entries, in any order.
    public let paths: [String]
    /// Takes encrypted entries, and what is protected inside the entries as far as the journals of it are open. Only
    /// after the person confirmed that the PDF is readable by everybody who gets it.
    let opensProtected: Bool
    /// Asked before every step, the last time right before the file is put in its place; `false` stops the export.
    let mayExport: @Sendable () -> Bool
    /// The text of an entry, asked for just before it is rendered.
    public let read: (String) async throws -> String

    public init(title: String, paths: [String], read: @escaping (String) async throws -> String) {
        self.init(title: title, paths: paths, opensProtected: false, mayExport: { true }, read: read)
    }

    init(
        title: String, paths: [String], opensProtected: Bool, mayExport: @escaping @Sendable () -> Bool,
        read: @escaping (String) async throws -> String
    ) {
        self.title = title
        self.paths = paths
        self.opensProtected = opensProtected
        self.mayExport = mayExport
        self.read = read
    }

    func check() throws {
        try Task.checkCancellation()
        guard mayExport() else { throw JournalPDFError.journalClosed }
    }
}

/// The export of entries of a journal as one PDF (ADR 0015, J9): the given entries in the order of their dates, each
/// starting on a new page, rendered like the PDF of a single note. The entries are rendered one after another, so
/// only one of them is held as a page; the memory grows by about the size of the file (``PDFFileJoiner``).
public struct JournalPDFExport: Sendable {
    /// Over 220 pixels per inch across the text of a page, and a photo of a phone takes a tenth of its size.
    static let pictureWidth = 1600

    private let temporary: TemporaryExports

    public init(temporary: TemporaryExports = TemporaryExports()) {
        self.temporary = temporary
    }

    /// The entries by date, those of one day by their number.
    public static func ordered(_ paths: [String], opensProtected: Bool = false) throws -> [String] {
        try entries(paths, opensProtected: opensProtected).map(\.path)
    }

    private static func entries(
        _ paths: [String], opensProtected: Bool
    ) throws -> [(name: JournalEntryName, path: String)] {
        guard !paths.isEmpty else { throw JournalPDFError.noEntries }
        let named = try paths.map { path -> (name: JournalEntryName, path: String) in
            guard let name = JournalEntryName.entry(at: path) else {
                throw JournalPDFError.notAnEntry(path)
            }
            guard opensProtected || !name.isProtected else { throw JournalPDFError.protectedEntry(path) }
            return (name, path)
        }
        return named.sorted { ($0.name, $0.path) < ($1.name, $1.path) }
    }

    /// Writes the entries to `url`; a failure or a cancelled task leaves what was there before.
    ///
    /// - Parameters:
    ///   - makeExporter: a page for the entry with the given path and text.
    ///   - progress: how many entries are done.
    @MainActor
    public func write(
        _ content: JournalPDFContent, to url: URL,
        makeExporter: (_ path: String, _ text: String) throws -> PreviewExporter, progress: (Int) -> Void = { _ in }
    ) async throws {
        let entries = try Self.entries(content.paths, opensProtected: content.opensProtected)
        // The pages hold the text of the entries: they lie in a protected folder that goes when the export ends.
        let joined = try await temporary.make(named: "joined.pdf") { joined in
            let joiner = try PDFFileJoiner(url: joined, title: content.title)
            for (index, (name, path)) in entries.enumerated() {
                try content.check()
                let part = joined.deletingLastPathComponent().appendingPathComponent("\(index).pdf")
                let text = JournalEntryHeading.added(to: try await content.read(path), of: name)
                try content.check()
                let exporter = try makeExporter(path, text)
                exporter.maxPictureWidth = Self.pictureWidth
                try await exporter.loadForPrinting(text: text, notePath: path)
                try content.check()
                try await exporter.writePDF(to: part, title: content.title)
                try joiner.append(part)
                progress(index + 1)
            }
            try joiner.finish()
        }
        defer { temporary.remove(joined) }
        try content.check()
        let mayExport = content.mayExport
        try await OffMain.job { try Self.place(joined, at: url, mayExport: mayExport) }.value
    }

    /// Puts the finished file to `url`, which may be on another disk: it is copied there first, then it replaces what
    /// was there at once. `mayExport` decides after the copying, which may take long.
    nonisolated static func place(_ file: URL, at url: URL, mayExport: () -> Bool = { true }) throws {
        let manager = FileManager.default
        let folder = try manager.url(
            for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: url, create: true)
        defer { try? manager.removeItem(at: folder) }
        let ready = folder.appendingPathComponent(url.lastPathComponent)
        try manager.moveItem(at: file, to: ready)
        guard mayExport() else { throw JournalPDFError.journalClosed }
        if manager.fileExists(atPath: url.path) {
            _ = try manager.replaceItemAt(url, withItemAt: ready)
        } else {
            try manager.moveItem(at: ready, to: url)
        }
    }
}

extension PreviewHost {
    /// Exports entries of a journal of `session` as one PDF. Without ``JournalPDFContent/opensProtected`` nothing
    /// encrypted is opened: a protected picture in an entry gives the placeholder of a locked session.
    public func writeJournalPDF(
        _ content: JournalPDFContent, to url: URL, session: VaultSession, theme: ActiveTheme,
        temporary: TemporaryExports = TemporaryExports(), progress: (Int) -> Void = { _ in }
    ) async throws {
        let index = NoteLinkIndex(root: session.root)
        try await JournalPDFExport(temporary: temporary).write(
            content, to: url,
            makeExporter: { path, text in
                guard
                    let exporter = makeExporter(
                        session: session, note: path, text: text, theme: theme, index: index,
                        opensProtected: content.opensProtected)
                else { throw PreviewExportError.noContent }
                return exporter
            }, progress: progress)
    }
}
