import Foundation
import MarkdownKit

extension AttachmentProtection {
    /// A destination written `//images/photo.png` is no external URL for the preview: it is a path from the root of
    /// the vault (`resolveRelative` of `util.js` starts at the root for a leading `/` and skips every empty segment,
    /// so `//a` and `///a` are `/a`). An image reads the whole destination (`#` is part of the name), a link the
    /// part before its `#fragment`; a definition that an image and a link share has both readings.
    static func protocolRelativeLinks(in document: MarkdownDocument) -> [FileLink] {
        document.links.filter {
            ($0.kind == .image || $0.kind == .markdown) && $0.isExternal && $0.target.hasPrefix("//")
        }.flatMap { link -> [FileLink] in
            guard let range = link.targetRange, let written = written(range, in: document.text) else { return [] }
            if link.kind == .image { return protocolRelativeImage(written, range: range).map { [$0] } ?? [] }
            var readings = protocolRelativeLink(written, range: range).map { [$0] } ?? []
            guard link.isUsedByImage else { return readings }
            // A mixed definition: both readings are marked, so a copy of either one refuses the rewrite.
            if var whole = protocolRelativeImage(written, range: range) {
                whole.isImage = false
                readings.append(whole)
            }
            return readings.map {
                var reading = $0
                reading.isMixedReference = true
                return reading
            }
        }
    }

    /// The destination at `range` as written, with the Markdown escapes resolved but not percent-decoded: the preview
    /// splits off the fragment and decodes once, in that order.
    private static func written(_ range: Range<Int>, in text: String) -> String? {
        let source = text as NSString
        guard range.lowerBound >= 0, range.upperBound <= source.length else { return nil }
        return VaultURL.unescapingMarkdown(
            source.substring(with: NSRange(location: range.lowerBound, length: range.count)))
    }

    /// The path of the vault the preview shows for `//path` (as written, percent-decoded here once): from the root,
    /// without the empty segments.
    private static func rootPath(_ written: String) -> String? {
        let decoded = written.removingPercentEncoding ?? written
        let path = decoded.split(separator: "/").joined(separator: "/")
        return path.isEmpty ? nil : "/" + path
    }

    /// An image at `//path` (as written) as the preview shows it.
    private static func protocolRelativeImage(_ written: String, range: Range<Int>) -> FileLink? {
        guard let path = rootPath(written) else { return nil }
        var file = FileLink(target: path, targetRange: range, percentEncoded: true)
        file.isImage = true
        file.isWholeDestination = true
        return file
    }

    /// A link to `//path#fragment` (as written) as the preview follows it: the path before the `#`.
    private static func protocolRelativeLink(_ written: String, range: Range<Int>) -> FileLink? {
        let path = written.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
        guard let path = rootPath(String(path)) else { return nil }
        return FileLink(target: path, targetRange: range, percentEncoded: true)
    }

    /// The destinations of the links and images that span lines, those not at a range in `seen`. One that starts
    /// with `//` is a path from the root of the vault (`protocolRelativeLinks`).
    static func multilineLinks(in document: MarkdownDocument, besides seen: Set<Range<Int>>) -> [FileLink] {
        document.inlineDestinations.filter { !seen.contains($0.range) }.compactMap {
            if $0.target.hasPrefix("//") {
                guard let written = written($0.range, in: document.text) else { return nil }
                return $0.isImage
                    ? protocolRelativeImage(written, range: $0.range) : protocolRelativeLink(written, range: $0.range)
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
    /// A link opens the part up to the `#` (the renderer splits the fragment off): where that names a file, the
    /// reading of its whole destination is left out.
    static func shownReadings(of links: [FileLink], from note: String, index: NoteLinkIndex) -> [FileLink] {
        func resolves(_ link: FileLink) -> Bool {
            index.resolveAttachment(linkTarget: link.target, isWikilink: false, from: note) != nil
        }
        let shownWhole = Set(
            links.filter { $0.isImage && $0.isWholeDestination && !$0.isMixedReference && resolves($0) }
                .compactMap(\.targetRange))
        let shownCut = Set(
            links.filter {
                !$0.isImage && !$0.isWholeDestination && !$0.isMixedReference && !$0.isWikilink && resolves($0)
            }
            .compactMap(\.targetRange))
        guard !shownWhole.isEmpty || !shownCut.isEmpty else { return links }
        return links.filter { link in
            guard !link.isMixedReference, let range = link.targetRange else { return true }
            if link.isImage { return link.isWholeDestination || !shownWhole.contains(range) }
            return !link.isWholeDestination || !shownCut.contains(range)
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
    /// The `#` characters, and the character references that stand for one (`&#35;`, `&num;`, `&#x23;`), replaced.
    /// The `#` of another reference (`&#38;`) is not one. `except` is the character that starts a reference.
    func replacingHashes(except: Character, with replacement: String) -> String {
        var result = ""
        var index = startIndex
        while index < endIndex {
            let character = self[index]
            let next = self.index(after: index)
            if character == except, let end = self[next...].prefix(32).firstIndex(of: ";") {
                let reference = String(self[index...end])
                let decoded = VaultURL.unescapingMarkdown(reference)
                if decoded == "#" {
                    result += replacement
                    index = self.index(after: end)
                    continue
                }
                if decoded != reference {
                    result += reference
                    index = self.index(after: end)
                    continue
                }
            }
            result += character == "#" ? replacement : String(character)
            index = next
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
            // `//vault/…` in Markdown is a path of the vault for the renderer (`protocolRelativeLinks`), not a URL.
            let vault =
                written.hasPrefix("//")
                ? nil : link(target: VaultURL.unescapingMarkdown(written), range: destination.range)
            if let vault {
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
