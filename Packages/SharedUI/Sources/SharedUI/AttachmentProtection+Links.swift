import Foundation
import MarkdownKit
import VaultKit

// Redirecting the links of plain notes to renamed attachments (docs/16, "Sdílené přílohy při zamykání").

extension AttachmentProtection {
    /// Writes the links of the plain note `note` that point to the attachments in `renames` (path to new plain name,
    /// same folder) with the new name. Only the file name inside the link changes; a `#page=3` and everything else stay.
    /// A new name with a `/` is a path in the vault (the attachment moves): the link is written for that place.
    /// Returns `false` when the note could not be read or written, or when it changed after it was read (it is left
    /// as it was: a concurrent edit is never overwritten). `whileLocking`: the caller holds the note in the lock gate
    /// of the vault. `beforeWrite` runs between reading and writing (tests).
    static func redirectLinks(
        vault: Vault, tree: TreeItem, note: String, renames: [String: String], whileLocking: Bool = false,
        beforeWrite: (() -> Void)? = nil
    ) -> Bool {
        guard !renames.isEmpty, let url = try? vault.url(for: note), let data = try? Data(contentsOf: url),
            let text = NoteText.decode(data)
        else { return false }
        let result: String
        switch redirectedText(text, of: note, tree: tree, renames: renames) {
        case .invalid: return false
        case .unchanged: return true
        case .rewritten(let rewritten): result = rewritten
        }
        let hadBOM = data.starts(with: [0xEF, 0xBB, 0xBF])
        beforeWrite?()
        // Only while the note is still the text the links were found in.
        do {
            let written = (hadBOM ? "\u{FEFF}" : "") + result
            // The note is held by the locking that calls this (the gate refuses other writers, not this one).
            if whileLocking {
                try vault.replaceNoteWhileLocking(written, at: note, ifUnchangedFrom: text)
            } else {
                try vault.replaceNote(written, at: note, ifUnchangedFrom: text)
            }
        } catch { return false }
        return true
    }

    /// `text` (the text of `note`) with the destinations of the links to the attachments in `renames` rewritten:
    /// `unchanged` when no link changes, `invalid` when a link range does not fit the text.
    enum Redirect: Equatable {
        case unchanged
        case rewritten(String)
        case invalid
    }

    static func redirectedText(
        _ text: String, of note: String, tree: TreeItem, renames: [String: String]
    ) -> Redirect {
        let index = NoteLinkIndex(root: tree)
        // By the range they replace: a second reading of one destination is found without a walk of all edits.
        var edits: [Range<Int>: String] = [:]
        let source = text as NSString
        let links = fileLinks(in: text)
        if hasUnrewritableReference(links, of: note, index: index, renames: renames) { return .invalid }
        for link in shownReadings(of: links, from: note, index: index) {
            guard
                let target = index.resolveAttachment(linkTarget: link.target, isWikilink: link.isWikilink, from: note),
                let newName = renames[target.path], let range = link.targetRange
            else { continue }
            let nsRange = NSRange(location: range.lowerBound, length: range.count)
            guard nsRange.location >= 0, NSMaxRange(nsRange) <= source.length else { return .invalid }
            // Two readings of one destination: rewritten once, an image as a whole (as the preview), a link to the `#`.
            if edits[range] != nil, !(link.isWholeDestination && link.isImage) { continue }
            var written = source.substring(with: nsRange)
            if link.isWholeDestination { written = written.replacingHashes(except: "&", with: "%23") }
            if link.isVaultURL {
                guard let url = redirectedVaultURL(written, to: newName, from: target.path) else { return .invalid }
                edits[range] = url
                continue
            }
            if newName.contains("/") {
                guard let moved = movedDestination(link, to: newName, from: note) else { return .invalid }
                edits[range] = moved + written[fragmentSeparator(in: written)...]
                continue
            }
            edits[range] = replacingFileName(
                in: written, with: newName, percentEncoded: link.percentEncoded, decoded: link.target)
        }
        guard !edits.isEmpty else { return .unchanged }
        let result = NSMutableString(string: text)
        for (range, replacement) in edits.sorted(by: { $0.key.lowerBound > $1.key.lowerBound }) {
            result.replaceCharacters(in: NSRange(location: range.lowerBound, length: range.count), with: replacement)
        }
        return .rewritten(result as String)
    }

    /// What `link` of `note` says for the attachment that moved to `place`: a wikilink with a bare name the new name, one
    /// with a path the new path (the bare name may be that of a note), any other link the relative path. `nil` when a
    /// wikilink cannot hold the path.
    private static func movedDestination(_ link: FileLink, to place: String, from note: String) -> String? {
        guard link.isWikilink else {
            return VaultPath.components(AttachmentLink.relativePath(from: note, to: place))
                .map(AttachmentLink.encodedSegment).joined(separator: "/")
        }
        guard link.target.contains("/") else { return VaultPath.name(of: place) }
        return place.contains { "[]#^|".contains($0) } ? nil : place
    }

    /// `attachments/photo.jpg#page=2` with `photo-2.jpg` gives `attachments/photo-2.jpg#page=2`.
    /// `decoded` is the destination as the model reads it (backslashes, character references and percent encoding
    /// resolved). When the written text does not split into the same segments (`attachments%2Fpic.png`), the new
    /// destination is built from the decoded segments and written out again, so that the model and the renderer
    /// read the folder of the file back.
    static func replacingFileName(
        in written: String, with name: String, percentEncoded: Bool, decoded: String? = nil
    ) -> String {
        let fragmentStart = fragmentSeparator(in: written)
        let path = written[..<fragmentStart]
        let fragment = written[fragmentStart...]
        var parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !parts.isEmpty else { return written }
        if let decoded {
            let rooted = written.hasPrefix("/") && !decoded.hasPrefix("/")
            let segments = decoded.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            let writtenCount = rooted ? parts.count - 1 : parts.count
            if segments.count != writtenCount, segments.count > 1 {
                let kept = segments.dropLast().map { percentEncoded ? AttachmentLink.encodedSegment($0) : $0 }
                let name = percentEncoded ? AttachmentLink.encodedSegment(name) : name
                return (rooted ? "/" : "") + (kept + [name]).joined(separator: "/") + fragment
            }
        }
        parts[parts.count - 1] = percentEncoded ? AttachmentLink.encodedSegment(name) : name
        return parts.joined(separator: "/") + fragment
    }

    /// Where the fragment of a written destination starts, as the renderer reads it: a `#`, `\#`, or a character
    /// reference that stands for `#` (`&#35;`, `&num;`). The `#` inside another reference (`&#38;`) is not it.
    static func fragmentSeparator(in written: String) -> String.Index {
        var index = written.startIndex
        while index < written.endIndex {
            let character = written[index]
            let next = written.index(after: index)
            if character == "#" { return index }
            if character == "\\", next < written.endIndex {
                if written[next] == "#" { return index }
                if written[next].isASCII, written[next].isPunctuation || written[next].isSymbol {
                    index = written.index(after: next)
                    continue
                }
            }
            if character == "&", let end = written[next...].prefix(32).firstIndex(of: ";") {
                let reference = written[index...end]
                let decoded = VaultURL.unescapingMarkdown(String(reference))
                if decoded == "#" { return index }
                if decoded != reference {
                    index = written.index(after: end)
                    continue
                }
            }
            index = next
        }
        return written.endIndex
    }
}
