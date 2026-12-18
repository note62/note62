import Foundation
import LockKit
import MarkdownKit
import PreviewKit
import VaultKit

/// `![[data/sales.csv]]` and `![](data/sales.csv)` in a note (docs/22 "Data ze souboru CSV"): the page draws the file
/// as a table with the renderer of the tables of a note. As for a diagram file (``DiagramEmbeds``), the page renders an
/// embedded note from its text (`PreviewEnvironment.embeddedNotes`), so the host reads the file (the same rules of access:
/// inside the vault, a protected file only in an unlocked session) and gives the page the table of the file as that
/// text, at the path ``CSVFile/embedPath(for:)``. The page reads nothing itself.
enum CSVEmbeds {
    /// The CSV files a note embeds: the wikilink embeds by the target as written (the page looks it up in its link
    /// map), the images `![](x.csv)` by the path the page makes of the destination (relative to the note), which may
    /// differ from the stored path in case, and the paths of all of them.
    struct Files: Equatable {
        var wikilinks: [String: String] = [:]
        var images: [String: String] = [:]
        var paths: Set<String> = []
    }

    /// A quick check before the note is parsed: the text embeds something and names a `.csv`.
    static func mightEmbed(_ text: String) -> Bool {
        text.contains("![") && text.range(of: ".csv", options: .caseInsensitive) != nil
    }

    /// The CSV files that `text` (the note `note`) embeds, as the index resolves them.
    static func files(in text: String, from note: String, index: NoteLinkIndex) -> Files {
        var result = Files()
        guard mightEmbed(text) else { return result }
        for link in MarkdownDocument(text).links where link.isEmbed && !link.isExternal && CSVFile.isCSV(link.target) {
            let isWikilink = link.kind == .embed
            guard let found = index.resolveAttachment(linkTarget: link.target, isWikilink: isWikilink, from: note),
                isCSV(found.path)
            else { continue }
            result.paths.insert(found.path)
            if isWikilink {
                result.wikilinks[link.target] = found.path
            } else if let written = VaultSession.relativePath(link.target, from: note) {
                result.images[written] = found.path
            }
        }
        return result
    }

    /// Whether `path` (as stored) is a CSV file, protected or not.
    static func isCSV(_ path: String) -> Bool { CSVFile.isCSV(DiagramEmbeds.shownPath(path)) }

    /// The link entries of the embeds (wikilinks and images), by the path of the page.
    static func links(of files: Files) -> [String: PreviewLinkTarget] {
        files.wikilinks.merging(files.images) { wikilink, _ in wikilink }.mapValues {
            PreviewLinkTarget(path: CSVFile.embedPath(for: DiagramEmbeds.shownPath($0)), isAmbiguous: false)
        }
    }

    /// The text the page needs for each CSV file: its table, by the path of the page. A file that is missing, too big
    /// or not text has no entry, so the page shows the embed as not found.
    static func texts(of files: Files, vault: Vault, session: LockSession? = nil) -> [String: String] {
        var result: [String: String] = [:]
        for path in files.paths {
            guard let source = DiagramEmbeds.source(path, vault, session) else { continue }
            result[CSVFile.embedPath(for: DiagramEmbeds.shownPath(path))] = CSVFile.previewMarkdown(for: source)
        }
        return result
    }
}
