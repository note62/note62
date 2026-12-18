import Foundation
import VaultKit

/// A reference in a note from outside the vault to a local file that lies in the folder of the note or below it
/// (docs/05, docs/09): an image `![](…)`, a link `[](…)` or an embed `![[…]]`.
struct ExternalFileReference: Equatable {
    enum Form: Equatable {
        /// The destination of a Markdown link or image.
        case markdown
        /// The name in `![[…]]`.
        case wikilink
    }

    let form: Form
    /// The part of the text that names the file (UTF-16 range): the path without a `#fragment` or `?query`.
    let range: NSRange
    /// The file on disk.
    let file: URL
}

/// Finds the files a note from outside the vault refers to and rewrites the references after the files were stored in
/// the vault. Nothing is read here, only looked at: whether a file exists is the one question put to the disk.
enum ExternalFileAttachments {
    /// The most files one copy takes along (the size of each is limited as when attaching, `VaultSession`).
    static let maximumFiles = 100
    /// The most references looked at in one text.
    static let maximumReferences = 500

    private static let markdownLink = try? NSRegularExpression(
        pattern: #"\]\(\s*(<[^>\n]*>|(?:\\.|[^()\s\n\\]|\([^()\s\n]*\))*)"#)
    private static let wikiEmbed = try? NSRegularExpression(pattern: #"!\[\[([^\]\|\n#]+)"#)
    private static let scheme = try? NSRegularExpression(pattern: #"^[A-Za-z][A-Za-z0-9+.\-]*:"#)
    private static let fence = try? NSRegularExpression(
        pattern:
            #"^(?:[ ]{0,3}>[ ]?)*[ ]{0,3}(`{3,}|~{3,})[^\n]*\n[\s\S]*?(?:\n(?:[ ]{0,3}>[ ]?)*[ ]{0,3}\1[`~]*[ \t]*(?=\n|$)|\z)"#,
        options: [.anchorsMatchLines])
    /// A run of backticks closed by a run of the same length (not by a longer or a shorter one), within a paragraph.
    private static let codeSpan = try? NSRegularExpression(
        pattern: #"(?<!`)(`+)(?!`)(?:[^\n]|\n(?!\s*\n))+?(?<!`)\1(?!`)"#)

    /// Whether the text may refer to a file at all (a cheap look before the folder of the file is asked for).
    static func mayReferenceFiles(_ text: String) -> Bool {
        text.contains("](") || text.contains("![[")
    }

    /// The references of `text` (a note in `folder`) to files below `folder`. `note` is the file of the note itself
    /// (never a reference). Links to the web, to other notes, to a place in the note, to paths outside the folder,
    /// absolute paths and missing files are not returned.
    static func references(in text: String, folder: URL, excluding note: URL) -> [ExternalFileReference] {
        guard let markdownLink, let wikiEmbed, let scheme else { return [] }
        let masked = maskedCode(text)
        let whole = NSRange(location: 0, length: (masked as NSString).length)
        var found: [ExternalFileReference] = []
        let root = folder.resolvingSymlinksInPath().standardizedFileURL
        let own = note.resolvingSymlinksInPath().standardizedFileURL

        func add(_ form: ExternalFileReference.Form, range: NSRange, raw: String, fallbackFolder: Bool) {
            guard found.count < maximumReferences else { return }
            var trimmed = raw
            // `a.png#x` and `a.png?x`: the file is the part before.
            // `&#38;` is a character reference, not a fragment.
            var previous: Character = " "
            var cut = trimmed.endIndex
            for index in trimmed.indices {
                let character = trimmed[index]
                if character == "?" || (character == "#" && previous != "&") {
                    cut = index
                    break
                }
                previous = character
            }
            trimmed = String(trimmed[..<cut])
            let length = (trimmed as NSString).length
            guard length > 0 else { return }
            let range = NSRange(location: range.location, length: length)
            guard
                let file = resolve(
                    trimmed, folder: root, own: own, decode: form == .markdown, fallbackFolder: fallbackFolder)
            else { return }
            found.append(ExternalFileReference(form: form, range: range, file: file))
        }

        let nsText = masked as NSString
        for match in markdownLink.matches(in: masked, range: whole) {
            // The destination of a link or an image: a bracket opens the label before it in the paragraph (a label may span lines; a linked image
            // `[![a](a.png)](b.pdf)` has two destinations, so the opening bracket is not part of the match).
            let before = NSRange(location: 0, length: match.range.location)
            let newline = nsText.range(of: #"\n[ \t]*\n"#, options: [.backwards, .regularExpression], range: before)
            let lineStart = newline.location == NSNotFound ? 0 : newline.upperBound
            let label = NSRange(location: lineStart, length: match.range.location - lineStart)
            guard nsText.range(of: "[", range: label).location != NSNotFound else { continue }
            var range = match.range(at: 1)
            var raw = nsText.substring(with: range)
            if raw.hasPrefix("<"), raw.hasSuffix(">"), raw.count >= 2 {
                range = NSRange(location: range.location + 1, length: range.length - 2)
                raw = nsText.substring(with: range)
            }
            if scheme.firstMatch(in: raw, range: NSRange(location: 0, length: (raw as NSString).length)) != nil {
                continue
            }
            add(.markdown, range: range, raw: raw, fallbackFolder: false)
        }
        for match in wikiEmbed.matches(in: masked, range: whole) {
            let range = match.range(at: 1)
            add(.wikilink, range: range, raw: nsText.substring(with: range), fallbackFolder: true)
        }
        return found.sorted { $0.range.location < $1.range.location }
    }

    /// `text` with fenced code blocks, indented code blocks and code spans blanked (same length, line breaks kept), so
    /// a link in code is not a link.
    private static func maskedCode(_ text: String) -> String {
        // The indented blocks first, from the text as it was written: the blanked code below looks like indentation.
        var result = maskedIndentedCode(text) as NSString
        for expression in [fence, codeSpan].compactMap({ $0 }) {
            let matches = expression.matches(in: result as String, range: NSRange(location: 0, length: result.length))
            for match in matches.reversed() {
                result =
                    result.replacingCharacters(in: match.range, with: blank(result.substring(with: match.range)))
                    as NSString
            }
        }
        return result as String
    }

    private static func blank(_ text: String) -> String {
        String(decoding: text.utf16.map { $0 == 10 ? 10 : 32 }, as: UTF16.self)
    }

    private static let listMarker = try? NSRegularExpression(pattern: #"^\s*(?:[-*+]|\d{1,9}[.)])[ \t]"#)

    /// Blanks the indented code blocks: lines indented by four spaces or a tab after a blank line (or at the start),
    /// unless they continue a list item, whose paragraphs are indented too.
    private static func maskedIndentedCode(_ text: String) -> String {
        var lines = text.components(separatedBy: "\n")
        var inCode = false
        var afterBlank = true
        var inList = false
        for index in lines.indices {
            let line = lines[index]
            let blankLine = line.allSatisfy { $0 == " " || $0 == "\t" }
            let indented = line.hasPrefix("    ") || line.hasPrefix("\t")
            if blankLine {
                afterBlank = true
                continue
            }
            if indented, !inList, inCode || afterBlank {
                inCode = true
                lines[index] = blank(line)
            } else {
                inCode = false
                if !indented {
                    let range = NSRange(location: 0, length: (line as NSString).length)
                    inList = listMarker?.firstMatch(in: line, range: range) != nil
                }
            }
            afterBlank = false
        }
        return lines.joined(separator: "\n")
    }

    private static let characterReference = try? NSRegularExpression(
        pattern: #"&(?:#[xX]([0-9A-Fa-f]{1,6})|#([0-9]{1,7})|(amp|lt|gt|quot|apos));"#)

    /// `&amp;` `&lt;` `&gt;` `&quot;` `&apos;` and the numeric references (`&#38;`, `&#x26;`) of a Markdown destination.
    private static func decodingCharacterReferences(_ text: String) -> String {
        guard text.contains("&"), let characterReference else { return text }
        let source = text as NSString
        var result = text as NSString
        let matches = characterReference.matches(in: text, range: NSRange(location: 0, length: source.length))
        for match in matches.reversed() {
            let replacement: String
            if match.range(at: 1).location != NSNotFound {
                replacement =
                    UInt32(source.substring(with: match.range(at: 1)), radix: 16).flatMap(Unicode.Scalar.init).map {
                        String($0)
                    } ?? ""
            } else if match.range(at: 2).location != NSNotFound {
                replacement =
                    UInt32(source.substring(with: match.range(at: 2))).flatMap(Unicode.Scalar.init).map { String($0) }
                    ?? ""
            } else {
                let names = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'"]
                replacement = names[source.substring(with: match.range(at: 3))] ?? ""
            }
            guard !replacement.isEmpty else { continue }
            result = result.replacingCharacters(in: match.range, with: replacement) as NSString
        }
        return result as String
    }

    /// The file `reference` names below `folder`, or `nil`.
    private static func resolve(
        _ reference: String, folder: URL, own: URL, decode: Bool, fallbackFolder: Bool
    ) -> URL? {
        var text = reference
        if decode {
            // `\(` and `\)` are escaped parentheses of the destination, `%20` a space.
            text = text.replacingOccurrences(
                of: #"\\([!-/:-@\[-`{-~])"#, with: "$1", options: .regularExpression)
            text = decodingCharacterReferences(text)
            text = text.removingPercentEncoding ?? text
        }
        guard !text.hasPrefix("/"), !text.contains("\\") else { return nil }
        var parts: [String] = []
        for part in text.split(separator: "/", omittingEmptySubsequences: true) {
            if part == "." { continue }
            if part == ".." {
                guard !parts.isEmpty else { return nil }  // above the folder of the note
                parts.removeLast()
            } else {
                parts.append(String(part))
            }
        }
        guard !parts.isEmpty else { return nil }
        var candidates = [parts]
        // `![[name.png]]` is found by its name in the vault (docs/05): next to the note, then in `attachments/`.
        if fallbackFolder, parts.count == 1 { candidates.append([AttachmentNaming.folderName, parts[0]]) }
        for candidate in candidates {
            let url = candidate.reduce(folder) { $0.appendingPathComponent($1) }
            if let file = existingFile(url, below: folder, own: own) { return file }
        }
        return nil
    }

    private static func existingFile(_ url: URL, below folder: URL, own: URL) -> URL? {
        let real = url.resolvingSymlinksInPath().standardizedFileURL
        // A symbolic link must not lead out of the folder.
        guard real.pathComponents.count > folder.pathComponents.count,
            Array(real.pathComponents.prefix(folder.pathComponents.count)) == folder.pathComponents,
            real != own,
            let values = try? real.resourceValues(forKeys: [.isRegularFileKey]), values.isRegularFile == true
        else { return nil }
        // Other notes are not attachments; they stay linked as they are.
        guard !["md", "markdown"].contains(real.pathExtension.lowercased()) else { return nil }
        return real
    }

    /// `text` with the references replaced by the places of the stored copies. `stored` holds the vault path of each
    /// copy by the file; `note` is the vault path of the new note (the path of a Markdown link is relative to it).
    static func rewritten(
        _ text: String, references: [ExternalFileReference], stored: [URL: String], note: String
    ) -> String {
        var result = text as NSString
        for reference in references.sorted(by: { $0.range.location > $1.range.location }) {
            guard let path = stored[reference.file] else { continue }
            let replacement: String
            switch reference.form {
            case .markdown:
                replacement = AttachmentLink.relativePath(from: note, to: path)
                    .split(separator: "/", omittingEmptySubsequences: false)
                    .map { AttachmentLink.encodedSegment(String($0)) }
                    .joined(separator: "/")
            case .wikilink:
                replacement = VaultPath.name(of: path)
            }
            result = result.replacingCharacters(in: reference.range, with: replacement) as NSString
        }
        return result as String
    }

    /// The distinct files of `references`, in the order of the text, at most ``maximumFiles``.
    static func files(of references: [ExternalFileReference]) -> [URL] {
        var seen = Set<URL>()
        var files: [URL] = []
        for reference in references where seen.insert(reference.file).inserted && files.count < maximumFiles {
            files.append(reference.file)
        }
        return files
    }
}
