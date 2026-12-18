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
    }

    /// A link to a file below the folder of the note.
    struct Reference: Equatable {
        /// Where the destination is in the text (UTF-16 offsets, as `Link.targetRange`).
        var range: Range<Int>
        /// The path of the file relative to the folder of the note, normalized (`img/pic.png`).
        var path: String
        /// What follows the path in the destination (`#page=2`), kept as it was written.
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
                    candidates.append(Candidate(target: link.target, range: range, isWiki: link.kind == .embed))
                }
            }
        }
        // `inlineDestinations` does not know indented code, inline code or math (it is a superset of what is shown).
        let hidden = hiddenRanges(of: document)
        for found in document.inlineDestinations where !known.contains(found.range) {
            let visible = !isHidden(found.range.lowerBound, in: hidden)
            if visible, Link.kind(ofTarget: found.target) != .note, !found.target.contains("://") {
                candidates.append(Candidate(target: found.target, range: found.range, isWiki: false))
            }
        }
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
            let suffix = written.firstIndex(of: "#").map { String(written[$0...]) } ?? ""
            result.append(Reference(range: candidate.range, path: path, suffix: suffix, isWiki: candidate.isWiki))
        }
        return result
    }

    /// The ranges of code, comments and math, sorted and disjoint (what the tokenizer marks as such).
    private static func hiddenRanges(of document: MarkdownDocument) -> [Range<Int>] {
        var ranges: [Range<Int>] = []
        for token in document.tokens {
            switch token.kind {
            case .inlineCode, .indentedCode, .codeBlock, .comment, .math, .mathBlock: ranges.append(token.range)
            default: continue
            }
        }
        ranges.sort { $0.lowerBound < $1.lowerBound }
        var merged: [Range<Int>] = []
        for range in ranges {
            if let last = merged.last, range.lowerBound <= last.upperBound {
                merged[merged.count - 1] = last.lowerBound..<max(last.upperBound, range.upperBound)
            } else {
                merged.append(range)
            }
        }
        return merged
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

    /// The distinct files of `references` that exist as regular files in `folder` or below it (symbolic links are
    /// followed and must not lead out), in the order of the text, by their relative path.
    static func existingFiles(of references: [Reference], inFolder folder: URL) -> [String: URL] {
        var found: [String: URL] = [:]
        for reference in references where found[key(reference.path)] == nil {
            let url = folder.appending(path: reference.path, directoryHint: .notDirectory)
            guard ExternalFilePlacement.relativePath(of: url, inFolder: folder) != nil,
                (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
            else { continue }
            found[key(reference.path)] = url
        }
        return found
    }

    /// The key of a relative path (a Mac volume does not tell `Pic.png` from `pic.png`).
    static func key(_ path: String) -> String { path.precomposedStringWithCanonicalMapping.lowercased() }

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
