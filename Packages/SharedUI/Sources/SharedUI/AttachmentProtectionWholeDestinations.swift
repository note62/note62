import Foundation
import MarkdownKit

extension AttachmentProtection {
    /// The destinations of the links and images that span lines, those not at a range in `seen`.
    static func multilineLinks(in document: MarkdownDocument, besides seen: Set<Range<Int>>) -> [FileLink] {
        document.inlineDestinations.filter { !seen.contains($0.range) }.map {
            var file =
                link(target: $0.target, range: $0.range)
                ?? FileLink(target: $0.target, targetRange: $0.range, percentEncoded: true)
            file.isImage = $0.isImage
            return file
        }
    }

    /// The images whose destination starts with `#` (`![](#photo.png)`): the model reads an empty target, the preview
    /// shows the file `#photo.png`; so does a definition that an image uses, with or without a link using it too (a
    /// mixed one). A `#x` of a link alone is an anchor and is not one of these.
    static func emptyImages(in document: MarkdownDocument) -> [FileLink] {
        document.links.filter { ($0.kind == .image || $0.isUsedByImage) && $0.target.isEmpty && $0.targetRange != nil }
            .map {
                var file = FileLink(target: "", targetRange: $0.targetRange, percentEncoded: true)
                file.isImage = $0.kind == .image
                file.isMixedReference = $0.kind != .image
                return file
            }
    }

    /// The renderer resolves the destination of an image as a whole path (`![](attachments/photo#1.png)` shows
    /// `attachments/photo#1.png`, see `resolveRelative` and `vaultURL` of the web preview), but the model reads a link
    /// target up to the `#`. For every destination with a `#` this adds the reading of the renderer; one that names no
    /// file of the vault is ignored by the callers.
    static func wholeDestinations(of links: [FileLink], in text: String) -> [FileLink] {
        let source = text as NSString
        var result: [FileLink] = []
        for link in links where !link.isWikilink && !link.isVaultURL && link.percentEncoded {
            guard let range = link.targetRange, range.lowerBound >= 0, range.upperBound <= source.length else {
                continue
            }
            let written = VaultURL.unescapingMarkdown(
                source.substring(with: NSRange(location: range.lowerBound, length: range.count)))
            guard written.contains("#"), link.isImage || link.isMixedReference || !written.hasPrefix("#") else {
                continue
            }
            let target = written.removingPercentEncoding ?? written
            guard target != link.target, !isVaultURL(target) else { continue }
            var whole = FileLink(target: target, targetRange: range, percentEncoded: true)
            whole.isWholeDestination = true
            whole.isImage = link.isImage
            whole.isMixedReference = link.isMixedReference
            result.append(whole)
        }
        return result
    }
}

extension AttachmentProtection {
    /// `links` without the readings the preview does not show: where the whole destination of an image names a file,
    /// the image shows that file, so its reading up to the `#` is left out (whether or not either file is renamed).
    static func shownReadings(of links: [FileLink], from note: String, index: NoteLinkIndex) -> [FileLink] {
        let shownWhole = Set(
            links.filter { link in
                link.isImage && link.isWholeDestination && !link.isMixedReference
                    && index.resolveAttachment(linkTarget: link.target, isWikilink: false, from: note) != nil
            }.compactMap(\.targetRange))
        guard !shownWhole.isEmpty else { return links }
        return links.filter { link in
            link.isWholeDestination || !link.isImage || link.isMixedReference
                || link.targetRange.map { !shownWhole.contains($0) } ?? true
        }
    }

    /// A definition that images and links share has two readings (the whole destination and the part before the `#`).
    /// When they name two different attachments and one of them is renamed, the text cannot be rewritten for both
    /// uses: the lock is refused, not an image left pointing at a file that is gone.
    static func hasUnrewritableReference(
        _ links: [FileLink], of note: String, index: NoteLinkIndex, renames: [String: String]
    ) -> Bool {
        var named: [Range<Int>: Set<String>] = [:]
        for link in links where link.isMixedReference {
            guard let range = link.targetRange,
                let target = index.resolveAttachment(linkTarget: link.target, isWikilink: false, from: note)
            else { continue }
            named[range, default: []].insert(target.path)
        }
        return named.values.contains { $0.count > 1 && $0.contains { renames[$0] != nil } }
    }
}

extension String {
    /// The `#` characters not directly after `except` (the `#` of `&#38;` is a character reference) replaced.
    func replacingHashes(except: Character, with replacement: String) -> String {
        var result = ""
        var previous: Character?
        for character in self {
            result += character == "#" && previous != except ? replacement : String(character)
            previous = character
        }
        return result
    }
}
