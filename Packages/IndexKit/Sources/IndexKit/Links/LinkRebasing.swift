import Foundation
import MarkdownKit
import VaultKit

extension LinkRefactor {
    /// `text` of the note `source`, written again as the text of the note `destination`: the relative paths of its
    /// links (Markdown links and images, reference definitions, wikilinks with `.` or `..`) are spelled again so that
    /// they point to the same files from the folder of `destination`. It is the spelling a move of a note uses
    /// (``LinkRendering``), so angle brackets, titles, encoding, code and escapes are handled the same way.
    /// External links, absolute paths, names, anchors and links that leave the vault stay as they are.
    public static func rebasingRelativeLinks(in text: String, from source: String, to destination: String) -> String {
        guard Keys.path(VaultPath.parent(of: source)) != Keys.path(VaultPath.parent(of: destination)) else {
            return text
        }
        let units = Array(text.utf16)
        var edits: [(range: Range<Int>, replacement: String)] = []
        for link in MarkdownDocument(text).links {
            guard !link.isExternal, !link.target.hasPrefix("/"), let parsed = ParsedLink(link),
                link.kind == .markdown || link.kind == .image || LinkTarget.isRelative(parsed),
                let pathRange = LinkRendering.pathRange(of: link, in: units), !pathRange.isEmpty,
                let target = LinkTarget.resolvedPath(raw: link.target, fromPath: source)
            else { continue }
            let site = LinkRendering.Site(link: link, parsed: parsed, units: units, pathRange: pathRange)
            guard let spelling = LinkRendering.spellings(at: site, target: target, from: destination).first,
                spelling.source != String(decoding: units[pathRange], as: UTF16.self)
            else { continue }
            edits.append((pathRange, spelling.source))
        }
        var result = units
        for edit in edits.sorted(by: { $0.range.lowerBound > $1.range.lowerBound }) {
            result.replaceSubrange(edit.range, with: Array(edit.replacement.utf16))
        }
        return String(decoding: result, as: UTF16.self)
    }
}
