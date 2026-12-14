import Foundation
import MarkdownKit

extension AttachmentProtection {
    /// An image written `![](//images/photo.png)` is no external URL for the preview: its renderer reads the whole
    /// destination as a path from the root of the vault (`resolveRelative` and `vaultURL` of `blocks.js` skip every
    /// empty segment, so `//a`, `///a` and `/a` are all `a`, and `#` is part of the name).
    static func protocolRelativeImages(in document: MarkdownDocument) -> [FileLink] {
        document.links.filter { $0.kind == .image && $0.isExternal && $0.target.hasPrefix("//") }.compactMap {
            guard let range = $0.targetRange else { return nil }
            return protocolRelativeImage($0.target, range: range)
        }
    }

    /// An image at `//path` as the preview shows it: the path of the vault without the empty segments.
    private static func protocolRelativeImage(_ target: String, range: Range<Int>) -> FileLink? {
        let decoded = target.removingPercentEncoding ?? target
        let path = decoded.split(separator: "/").joined(separator: "/")
        guard !path.isEmpty else { return nil }
        var file = FileLink(target: path, targetRange: range, percentEncoded: true)
        file.isImage = true
        file.isWholeDestination = true
        return file
    }

    /// The destinations of the links and images that span lines, those not at a range in `seen`. One that starts
    /// with `//` is a path of the vault for an image and an external address for a link.
    static func multilineLinks(in document: MarkdownDocument, besides seen: Set<Range<Int>>) -> [FileLink] {
        document.inlineDestinations.filter { !seen.contains($0.range) }.compactMap {
            if $0.target.hasPrefix("//") {
                return $0.isImage ? protocolRelativeImage($0.target, range: $0.range) : nil
            }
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

extension AttachmentProtection {
    /// The destinations of the link definitions of `document` that are files of the vault.
    static func definitionLinks(in document: MarkdownDocument) -> [FileLink] {
        let source = document.text as NSString
        var result: [FileLink] = []
        let tokens = document.tokens
        for (position, token) in tokens.enumerated() where token.kind == .linkDefinition {
            guard position + 1 < tokens.count else { continue }
            let destination = tokens[position + 1]
            guard destination.kind == .linkTarget, destination.range.lowerBound >= token.range.upperBound,
                destination.range.upperBound <= source.length
            else { continue }
            // Only a space, a line break (one) or the `<` of `<destination>` may lie between: a footnote definition
            // is not followed by a destination.
            let gap = source.substring(
                with: NSRange(
                    location: token.range.upperBound, length: destination.range.lowerBound - token.range.upperBound))
            guard gap.allSatisfy({ $0 == " " || $0 == "\t" || $0 == "\n" || $0 == "\r" || $0 == "<" }) else { continue }
            let written = source.substring(
                with: NSRange(location: destination.range.lowerBound, length: destination.range.count))
            let path = String(written[..<(written.firstIndex(of: "#") ?? written.endIndex)])
            let target = path.removingPercentEncoding ?? path
            let name = target.split(separator: "/", omittingEmptySubsequences: false).last.map(String.init) ?? ""
            let fileExtension = (name as NSString).pathExtension.lowercased()
            if let vault = link(target: VaultURL.unescapingMarkdown(written), range: destination.range) {
                result.append(vault)
                continue
            }
            let external =
                target.hasPrefix("//")
                || target.range(of: "^[A-Za-z][A-Za-z0-9+.-]+:", options: .regularExpression) != nil
            guard !target.isEmpty, !external, !fileExtension.isEmpty, fileExtension != "md", fileExtension != "markdown"
            else { continue }
            result.append(FileLink(target: target, targetRange: destination.range, percentEncoded: true))
        }
        return result
    }
}
