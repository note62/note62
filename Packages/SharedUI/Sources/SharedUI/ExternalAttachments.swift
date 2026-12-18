import Foundation
import MarkdownKit

/// The local files a note from outside the vault points to (docs/05, "Kopie souboru zvenku"): found in the links of
/// `MarkdownDocument` (the parser of the editor and the index, so code, comments, references, nested and multiline
/// links are what they are there), never by searching the text. Everything here is plain data and works off the main
/// actor.
enum ExternalAttachments {
    /// The most files one copy takes along (the rest of the links stays as it was).
    static let maximumFiles = 200

    private struct Candidate {
        var target: String
        var range: Range<Int>
        var isWiki: Bool
        /// The fragment as the model read it (decoded), nil for a destination the model does not have.
        var suffix: String?
    }

    /// A link to a file below the folder of the note.
    struct Reference: Equatable {
        /// Where the destination is in the text (UTF-16 offsets, as `Link.targetRange`).
        var range: Range<Int>
        /// The path of the file relative to the folder of the note, normalized (`img/pic.png`).
        var path: String
        /// What follows the path in the destination (`#page=2`).
        var suffix: String
        /// The link is a wiki embed (`![[file]]`): its new destination is the bare name of the copy.
        var isWiki: Bool
    }

    /// The links of `text` that may point to a local file, in the order of the text (no more than ``maximumFiles``
    /// different files; all links to those). Linear in the size of the text.
    static func references(in text: String) -> [Reference] {
        let document = MarkdownDocument(text)
        // What the model reports (a link on one line, wiki embeds, definitions) and the destinations of links that
        // span lines (`inlineDestinations` lists the others again: they are told apart by their range).
        var candidates: [Candidate] = []
        var known = Set<Range<Int>>()
        for link in document.links {
            guard let range = link.targetRange else { continue }
            known.insert(range)
            switch link.kind {
            case .wikilink: continue
            case .embed, .image, .markdown:
                if !link.isExternal, link.targetKind != .note {
                    let isWiki = link.kind == .embed
                    candidates.append(
                        Candidate(
                            target: link.target, range: range, isWiki: isWiki,
                            suffix: fragment(of: link, isWiki: isWiki)))
                }
            }
        }
        // `inlineDestinations` does not know indented code, inline code or math (it is a superset of what is shown): the
        // `[` that opens a link and its destination must not lie in any of them.
        let hidden = hiddenRanges(of: document)
        var titles: [Range<Int>] = []
        for found in document.inlineDestinations where found.spansLines && !known.contains(found.range) {
            guard let opener = found.labelStart, !isHidden(opener, in: hidden),
                !isHidden(found.range.lowerBound, in: hidden)
            else { continue }
            titles.append(found.range.upperBound..<max(found.range.upperBound, found.linkEnd))
            if Link.kind(ofTarget: found.target) != .note, !found.target.contains("://") {
                candidates.append(Candidate(target: found.target, range: found.range, isWiki: false, suffix: nil))
            }
        }
        // What the line-based model reads as a link inside the title of a link that spans lines is text.
        let inTitles = merged(titles)
        candidates.removeAll { isHidden($0.range.lowerBound, in: inTitles) }
        candidates.sort { $0.range.lowerBound < $1.range.lowerBound }
        var result: [Reference] = []
        var seen = Set<String>()
        for candidate in candidates {
            guard let path = relativePath(candidate.target) else { continue }
            let key = Self.key(path)
            if !seen.contains(key) {
                guard seen.count < maximumFiles else { continue }
                seen.insert(key)
            }
            let written = document.substring(candidate.range)
            // The fragment as written keeps everything (`#page=3&zoom=150`); the model's reading is for a delimiter that is
            // itself a character reference (`&#35;page=3`).
            let raw = fragment(of: written)
            let suffix = raw.isEmpty ? candidate.suffix ?? "" : raw
            result.append(Reference(range: candidate.range, path: path, suffix: suffix, isWiki: candidate.isWiki))
        }
        return result
    }

    /// The fragment of a link as the model read it (character references and escapes decoded), written again as it
    /// belongs in the destination: a page, a block, a heading.
    private static func fragment(of link: Link, isWiki: Bool) -> String {
        func written(_ text: String) -> String { isWiki ? text : AttachmentLink.encodedSegment(text) }
        if let page = link.page { return "#page=\(page)" }
        if let block = link.blockID { return "#^" + written(block) }
        if let heading = link.heading { return "#" + written(heading) }
        return ""
    }

    /// What follows the path in a destination as written (for a destination the model does not have): from the first `#` that is not the start of a character
    /// reference (`doc&#46;pdf#page=3` gives `#page=3`).
    static func fragment(of written: String) -> String {
        let characters = Array(written)
        var index = 0
        while index < characters.count {
            if characters[index] == "#" { return String(characters[index...]) }
            if characters[index] == "&" {
                // `&#46;`, `&#x2e;`, `&amp;`: up to the `;`, which belongs to the reference.
                var end = index + 1
                let inReference = { (character: Character) in
                    character == "#" || character.isLetter || character.isNumber
                }
                while end < characters.count, end - index <= 32, inReference(characters[end]) { end += 1 }
                if end < characters.count, characters[end] == ";", end > index + 1 {
                    index = end + 1
                    continue
                }
            }
            index += 1
        }
        return ""
    }

    /// The ranges of code, comments, math and frontmatter, sorted and disjoint (what the tokenizer marks as such).
    private static func hiddenRanges(of document: MarkdownDocument) -> [Range<Int>] {
        var ranges: [Range<Int>] = []
        for token in document.tokens {
            switch token.kind {
            case .inlineCode, .indentedCode, .codeBlock, .comment, .math, .mathBlock, .frontmatter,
                .frontmatterDelimiter, .frontmatterKey:
                ranges.append(token.range)
            default: continue
            }
        }
        return merged(ranges)
    }

    /// `ranges` sorted, with the ones that touch or overlap joined.
    private static func merged(_ ranges: [Range<Int>]) -> [Range<Int>] {
        var result: [Range<Int>] = []
        for range in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let last = result.last, range.lowerBound <= last.upperBound {
                result[result.count - 1] = last.lowerBound..<max(last.upperBound, range.upperBound)
            } else {
                result.append(range)
            }
        }
        return result
    }

    private static func isHidden(_ offset: Int, in ranges: [Range<Int>]) -> Bool {
        var low = 0
        var high = ranges.count
        while low < high {
            let mid = (low + high) / 2
            if ranges[mid].upperBound <= offset { low = mid + 1 } else { high = mid }
        }
        return low < ranges.count && ranges[low].lowerBound <= offset
    }

    /// The path relative to the folder of the note that a target names, nil when it is no path below the folder (an
    /// absolute path, one that leaves the folder).
    private static func relativePath(_ target: String) -> String? {
        guard !target.isEmpty, !target.hasPrefix("/"), !target.hasPrefix("~") else { return nil }
        var parts: [Substring] = []
        for part in target.split(separator: "/", omittingEmptySubsequences: true) {
            if part == "." { continue }
            if part == ".." {
                guard !parts.isEmpty else { return nil }
                parts.removeLast()
            } else {
                parts.append(part)
            }
        }
        return parts.isEmpty ? nil : parts.joined(separator: "/")
    }

    /// The file lies below the folder, both with symbolic links resolved and the names compared as they are: a volume
    /// that tells `Pic` from `pic` has two folders there (the case-insensitive `ExternalFilePlacement` is for Finder).
    private static func isBelow(_ file: URL, folder: URL) -> Bool {
        let root = folder.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        let target = file.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        return target.count > root.count && Array(target.prefix(root.count)) == root
    }

    /// A file a link names: where it is and which file it is (the same file under two spellings of its path, `Pic.png`
    /// and `pic.png` on a volume that does not tell them apart, has one identity; two files do not).
    struct SourceFile: Equatable {
        var url: URL
        var identity: String
    }

    /// The distinct files of `references` that exist as regular files in `folder` or below it (symbolic links are
    /// followed and must not lead out), by the key of their relative path.
    static func existingFiles(of references: [Reference], inFolder folder: URL) -> [String: SourceFile] {
        var found: [String: SourceFile] = [:]
        for reference in references where found[key(reference.path)] == nil {
            let linked = folder.appending(path: reference.path, directoryHint: .notDirectory)
            // A symbolic link that stays below the folder is followed: what is checked and copied is its target.
            let url = linked.resolvingSymlinksInPath()
            guard isBelow(url, folder: folder),
                (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true,
                let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
            else { continue }
            let device = (attributes[.systemNumber] as? NSNumber)?.stringValue ?? ""
            let node = (attributes[.systemFileNumber] as? NSNumber)?.stringValue ?? url.path
            found[key(reference.path)] = SourceFile(url: url, identity: device + ":" + node)
        }
        return found
    }

    /// The key of a relative path as written (NFC): two spellings that differ in case are two keys, because on a
    /// volume that tells them apart they are two files (`existingFiles` tells which are one file).
    static func key(_ path: String) -> String { path.precomposedStringWithCanonicalMapping }

    /// The text with the destinations of `references` replaced by what `replacement` returns for each (the destination
    /// of the copy of its file); a link it returns nil for stays as it was.
    static func rewritten(
        _ text: String, references: [Reference], replacement: (Reference) -> String?
    ) -> String {
        let units = Array(text.utf16)
        var result: [UInt16] = []
        result.reserveCapacity(units.count)
        var position = 0
        for reference in references.sorted(by: { $0.range.lowerBound < $1.range.lowerBound }) {
            guard reference.range.lowerBound >= position, reference.range.upperBound <= units.count,
                let new = replacement(reference)
            else { continue }
            result.append(contentsOf: units[position..<reference.range.lowerBound])
            result.append(contentsOf: Array(new.utf16))
            position = reference.range.upperBound
        }
        result.append(contentsOf: units[position...])
        return String(decoding: result, as: UTF16.self)
    }
}
