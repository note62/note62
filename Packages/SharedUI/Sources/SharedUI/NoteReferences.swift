import EditorKit
import Foundation
import LockKit
import MarkdownKit
import VaultKit

// The Links and Attachments tabs of the right panel (docs/09): what the open note links to and embeds. The data is
// computed from the text of the open note (not from the index), so it matches unsaved changes too. The views only
// show it.

/// A link of the note to another note (`[[Note#Heading]]`, `[text](Note.md)`, `![[Note]]`), the same target merged.
public struct OutgoingNoteLink: Identifiable, Hashable, Sendable {
    public var id: String { key }
    let key: String
    /// The name of the note (the file name without the extension); for a link that points nowhere the target as
    /// written.
    public let title: String
    /// The path of the note in the vault, `nil` when the link points nowhere.
    public let path: String?
    /// `#Heading` and `#^id` of the link, without the signs.
    public let heading: String?
    public let blockID: String?
    /// The target as written (without `#…`): what a new note is named after.
    public let written: String
    /// A Markdown link (`[text](path.md)`, a path relative to the note), not a wikilink (a name or a path from the
    /// root).
    public let isMarkdown: Bool
    /// Several notes are as near as the target.
    public let isAmbiguous: Bool
    /// The 0-based line of the first link of this kind.
    public let line: Int
    /// How many times the note links to this target.
    public let count: Int

    /// The target does not exist.
    public var isBroken: Bool { path == nil }

    /// Where a note for this link goes (the folder and the name) when it is written in the note `note`; `nil` when
    /// the link does not name a place in the vault (`../` out of it), so there is nothing to create.
    public func newNoteSpot(from note: String) -> (folder: String, name: String)? {
        NoteReferences.newNoteSpot(for: written, isMarkdown: isMarkdown, from: note)
    }

    /// `#Heading` or `^id` for the line under the title, nil for a link to the whole note.
    public var anchor: String? {
        if let heading { return "#" + heading }
        if let blockID { return "^" + blockID }
        return nil
    }
}

/// An external link of the note (`https://…`, `mailto:…`), the same address merged.
public struct WebLink: Identifiable, Hashable, Sendable {
    public var id: String { url }
    /// The address as written.
    public let url: String
    /// The text of the link, nil when it has none.
    public let label: String?
    /// The host of the address (the address of a `mailto:`).
    public let domain: String
    public let line: Int
    public let count: Int

    /// The address the system may open: `http`, `https` and `mailto` only (like links in the preview).
    public var openableURL: URL? {
        var written = url.hasPrefix("//") ? "https:" + url : url
        // A bare `www.example.com` has no scheme: it is a web address all the same.
        if !written.contains(":"), written.lowercased().hasPrefix("www.") { written = "https://" + written }
        guard let url = URL(string: written), let scheme = url.scheme?.lowercased(),
            ["http", "https", "mailto"].contains(scheme)
        else { return nil }
        return url
    }
}

/// The kinds the attachments are grouped by, in the order of the sections.
public enum AttachmentGroup: Int, CaseIterable, Sendable {
    case image
    case pdf
    case diagram
    case formula
    case other
}

/// A file the note links to or embeds, or a Mermaid diagram written in it.
public struct NoteAttachment: Identifiable, Hashable, Sendable {
    public var id: String { key }
    let key: String
    public let group: AttachmentGroup
    /// The file name as written in the vault (a protected file under its plain name). For a Mermaid block the first
    /// line of its source (`flowchart TD`), may be empty.
    public let name: String
    /// The path of the file in the vault, `nil` when the file is missing and for a Mermaid block.
    public let path: String?
    /// 1, 2, ... for a diagram block of the note (in the order of the text, all kinds together), `nil` for a file.
    public let blockNumber: Int?
    /// The kind of a diagram block, `nil` for a file.
    public let blockKind: CodeBlock.Kind?
    public let line: Int
    public let count: Int

    public var isDiagramBlock: Bool { blockNumber != nil && group == .diagram }
    /// A display formula block of the note (`$$ … $$`), not a file.
    public var isFormulaBlock: Bool { blockNumber != nil && group == .formula }
    /// A block of the text (a diagram or a formula), not a file.
    public var isBlock: Bool { blockNumber != nil }

    /// The proper name of the kind of a diagram block (`Graphviz`), `nil` for a file.
    public var blockKindName: String? {
        switch blockKind {
        case .mermaid: "Mermaid"
        case .plantuml: "PlantUML"
        case .graphviz: "Graphviz"
        case .markmap: "Markmap"
        default: nil
        }
    }
    /// A file that is not in the vault (the link is broken).
    public var isMissing: Bool { path == nil && blockNumber == nil }
}

/// Everything a note links to, in the order of its text.
public struct NoteReferences: Equatable, Sendable {
    public var notes: [OutgoingNoteLink] = []
    public var web: [WebLink] = []
    public var attachments: [NoteAttachment] = []

    public init(notes: [OutgoingNoteLink] = [], web: [WebLink] = [], attachments: [NoteAttachment] = []) {
        self.notes = notes
        self.web = web
        self.attachments = attachments
    }

    /// The attachments of one group, in the order of the text.
    public func attachments(in group: AttachmentGroup) -> [NoteAttachment] {
        attachments.filter { $0.group == group }
    }

    /// Splits the links of `text` (the note at `note`) into links to notes, to the web and to files. `resolver` says
    /// where a link points (nothing: nowhere). A link to the note itself (`[[#Heading]]`) is not listed. The same
    /// target is one entry with a count. Addresses are the links to the web, the bare ones and `<autolinks>` too.
    static func make(text: String, note: String, resolver: LinkResolver) -> NoteReferences {
        let document = MarkdownDocument(text)
        var builder = Builder()
        let own = VaultPath.normalized(note)
        var addresses: [Address] = []
        for link in document.links {
            if link.isExternal {
                addresses.append(
                    Address(
                        position: link.location.range.lowerBound, url: link.target, label: link.text,
                        line: link.location.line))
                continue
            }
            let editorLink = EditorLink(
                kind: Self.editorKind(link.kind), range: NSRange(location: 0, length: 0), target: link.target,
                heading: link.heading, blockID: link.blockID)
            if link.target.isEmpty { continue }
            let resolved = resolver.resolve(editorLink, from: note)
            let found = resolved.flatMap { resolver.index.item(at: $0.path) }
            if let found, found.isAttachment {
                builder.addAttachment(link, item: found)
            } else if let found, found.kind == .note {
                if VaultPath.normalized(found.id) == own { continue }
                builder.addNote(link, item: found, ambiguous: resolved?.isAmbiguous == true)
            } else if link.targetKind == .note {
                builder.addNote(link, item: nil, ambiguous: false)
            } else {
                builder.addAttachment(link, item: nil)
            }
        }
        for token in document.tokens where token.kind == .url {
            var address = document.substring(token.range)
            if address.hasPrefix("<"), address.hasSuffix(">") { address = String(address.dropFirst().dropLast()) }
            addresses.append(
                Address(
                    position: token.range.lowerBound, url: address, label: nil,
                    line: document.line(at: token.range.lowerBound)))
        }
        for address in addresses.sorted(by: { $0.position < $1.position }) {
            builder.addWeb(url: address.url, label: address.label, line: address.line)
        }
        var number = 0
        for block in document.codeBlocks where block.kind.isDiagram {
            number += 1
            builder.attachments.append(
                NoteAttachment(
                    key: "block|\(number)", group: .diagram, name: Self.firstLine(of: block.content), path: nil,
                    blockNumber: number, blockKind: block.kind, line: block.location.line, count: 1))
        }
        // Display math has its own section; inline `$x$` is not listed. The preview draws only `$$ … $$` as a
        // formula (a ```math fence stays plain code there), so `mathBlocks` is the one list.
        for (index, block) in document.mathBlocks.enumerated() {
            builder.attachments.append(
                NoteAttachment(
                    key: "formula|\(index + 1)", group: .formula,
                    name: Self.firstLine(of: Self.formulaSource(block.content)),
                    path: nil, blockNumber: index + 1, blockKind: nil, line: block.location.line, count: 1))
        }
        return NoteReferences(notes: builder.notes, web: builder.web, attachments: builder.attachments)
    }

    /// The formula without its `$$` markers (the block content has the marker lines in it).
    private static func formulaSource(_ content: String) -> String {
        var text = content.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("$$") { text.removeFirst(2) }
        if text.hasSuffix("$$") { text.removeLast(2) }
        return text
    }

    /// The first non-blank line of a block's source, trimmed (empty without one).
    private static func firstLine(of source: String) -> String {
        source.split(separator: "\n", omittingEmptySubsequences: true)
            .first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            .map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
    }

    /// A link to the web as it is found in the text, before the same addresses are merged.
    private struct Address {
        let position: Int
        let url: String
        let label: String?
        let line: Int
    }

    private static func editorKind(_ kind: Link.Kind) -> EditorLink.Kind {
        switch kind {
        case .wikilink: .wikilink
        case .embed: .embed
        case .markdown: .markdown
        case .image: .image
        }
    }

    /// Collects the entries and merges the same targets (the first place and the number of places are kept).
    private struct Builder {
        var notes: [OutgoingNoteLink] = []
        var web: [WebLink] = []
        var attachments: [NoteAttachment] = []
        private var noteIndex: [String: Int] = [:]
        private var webIndex: [String: Int] = [:]
        private var attachmentIndex: [String: Int] = [:]

        mutating func addNote(_ link: Link, item: TreeItem?, ambiguous: Bool) {
            let heading = link.heading.flatMap { $0.isEmpty ? nil : $0 }
            let block = link.blockID.flatMap { $0.isEmpty ? nil : $0 }
            let isMarkdown = link.kind == .markdown
            let written = isMarkdown ? link.target : link.noteReference
            let target = item.map { VaultPath.normalized($0.id) } ?? "?\(isMarkdown)|" + written.lowercased()
            let key = "note|\(target)|\(heading?.lowercased() ?? "")|\(block ?? "")"
            if let at = noteIndex[key] {
                let old = notes[at]
                notes[at] = OutgoingNoteLink(
                    key: key, title: old.title, path: old.path, heading: old.heading, blockID: old.blockID,
                    written: old.written, isMarkdown: old.isMarkdown, isAmbiguous: old.isAmbiguous, line: old.line,
                    count: old.count + 1)
                return
            }
            let title = item.map { Self.noteTitle($0) } ?? (link.noteReference as NSString).lastPathComponent
            noteIndex[key] = notes.count
            notes.append(
                OutgoingNoteLink(
                    key: key, title: title, path: item?.id, heading: heading, blockID: block,
                    written: written, isMarkdown: isMarkdown, isAmbiguous: ambiguous, line: link.location.line, count: 1
                ))
        }

        /// A bare e-mail address (`me@example.com`) is a `mailto:` link, the same as one written with the scheme.
        private static func withScheme(_ address: String) -> String {
            let bare = !address.contains(":") && !address.contains("/")
            return bare && address.contains("@") ? "mailto:" + address : address
        }

        mutating func addWeb(url written: String, label markdown: String?, line: Int) {
            let url = Self.withScheme(written)
            let label = markdown.flatMap { Self.plainText($0) }
            if let at = webIndex[url] {
                let old = web[at]
                web[at] = WebLink(
                    url: url, label: old.label ?? label, domain: old.domain, line: old.line, count: old.count + 1)
                return
            }
            webIndex[url] = web.count
            web.append(WebLink(url: url, label: label, domain: WebDomain.of(url), line: line, count: 1))
        }

        private static let escapable = Set("!\"#$%&'()*+,-./:;<=>?@[\\]^_`{|}~".utf16)

        /// The text of a label without its Markdown (`**bold**`, `` `code` ``, `\_`), `nil` when nothing is left.
        static func plainText(_ markdown: String) -> String? {
            let units = Array(markdown.utf16)
            var dropped = Set<Int>()
            for token in MarkdownDocument(markdown).tokens where token.kind == .syntaxMarker {
                dropped.formUnion(token.range)
            }
            for (i, unit) in units.enumerated() where unit == 0x5C && i + 1 < units.count {
                if escapable.contains(units[i + 1]) { dropped.insert(i) }
            }
            let kept = units.enumerated().filter { !dropped.contains($0.offset) }.map(\.element)
            let words = String(decoding: kept, as: UTF16.self).split(whereSeparator: \.isWhitespace)
            return words.isEmpty ? nil : words.joined(separator: " ")
        }

        mutating func addAttachment(_ link: Link, item: TreeItem?) {
            let key = "file|" + (item.map { VaultPath.normalized($0.id) } ?? "?" + link.target.lowercased())
            if let at = attachmentIndex[key] {
                let old = attachments[at]
                attachments[at] = NoteAttachment(
                    key: key, group: old.group, name: old.name, path: old.path, blockNumber: nil, blockKind: nil,
                    line: old.line,
                    count: old.count + 1)
                return
            }
            let group: AttachmentGroup
            let name: String
            if let item {
                name = LockedAttachment.plainName(of: item.name) ?? item.name
                if item.isDiagram {
                    group = .diagram
                } else {
                    switch item.attachmentKind {
                    case .image: group = .image
                    case .pdf: group = .pdf
                    case .other: group = .other
                    }
                }
            } else {
                name = (link.target as NSString).lastPathComponent
                group =
                    switch link.targetKind {
                    case .image: .image
                    case .pdf: .pdf
                    case .diagram: .diagram
                    default: .other
                    }
            }
            attachmentIndex[key] = attachments.count
            attachments.append(
                NoteAttachment(
                    key: key, group: group, name: name, path: item?.id, blockNumber: nil, blockKind: nil,
                    line: link.location.line,
                    count: 1))
        }

        private static func noteTitle(_ item: TreeItem) -> String {
            (LockedNoteName.stem(item.name) as NSString).lastPathComponent
        }
    }

    /// Where a note for a link that points nowhere goes, and its name. A wikilink names a path from the root (a leading
    /// `/`) or a place next to the note that has the link (`[[Folder/Name]]` adds the folder). A Markdown link is
    /// a path relative to the note (`../`, or from the root with a leading `/`), as the link resolves it. `nil` when
    /// the path leaves the vault or is not a path.
    public static func newNoteSpot(
        for written: String, isMarkdown: Bool = false, from note: String
    ) -> (folder: String, name: String)? {
        var path: String
        if isMarkdown {
            guard let relative = VaultSession.relativePath(written, from: note) else { return nil }
            path = relative
            if path.lowercased().hasSuffix(".md") { path.removeLast(3) }
        } else {
            path = written.split(separator: "/", omittingEmptySubsequences: true).joined(separator: "/")
            let base = VaultPath.parent(of: note)
            if !written.hasPrefix("/"), !base.isEmpty { path = VaultPath.join(base, path) }
        }
        let parts = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard let name = parts.last, !parts.contains(".."), !parts.contains(".") else { return nil }
        return (parts.dropLast().joined(separator: "/"), name)
    }
}

/// The host of an address for the list of external links.
enum WebDomain {
    /// The host of a web address, the address of a `mailto:`, and for another scheme (`obsidian://…`, `tel:…`) the
    /// scheme with its colon, which the system is not asked to open (it is not a host).
    static func of(_ address: String) -> String {
        var text = address.hasPrefix("//") ? "https:" + address : address
        if !text.contains(":"), text.lowercased().hasPrefix("www.") { text = "https://" + text }
        if text.lowercased().hasPrefix("mailto:") {
            let rest = text.dropFirst("mailto:".count)
            return String(rest.prefix { $0 != "?" })
        }
        guard let components = URLComponents(string: text), let scheme = components.scheme?.lowercased() else {
            return address
        }
        guard ["http", "https"].contains(scheme) else { return scheme + ":" }
        guard let host = components.host?.lowercased(), !host.isEmpty else { return address }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
}

extension VaultSession {
    /// The links, the addresses and the files of the text of the open note (`text`, which may not be saved yet). The
    /// text is read off the main thread, from the tree and the aliases as they are now.
    public func noteReferences(forText text: String, note: String) async -> NoteReferences {
        let resolver = linkResolver
        return await OffMain.job { NoteReferences.make(text: text, note: note, resolver: resolver) }.value
    }

    /// Opens the note a link of the panel points to (at its heading or block), `false` when there is none.
    @discardableResult
    public func open(_ link: OutgoingNoteLink, inNewTab: Bool = false) -> Bool {
        guard let path = link.path, root.item(at: path) != nil else { return false }
        let editorLink = EditorLink(
            kind: .wikilink, range: NSRange(location: 0, length: 0), target: link.written, heading: link.heading,
            blockID: link.blockID)
        let line = isLockedPath(path) ? nil : targetLine(of: editorLink, in: path)
        open(path, line: line, inNewTab: inNewTab)
        return true
    }

    /// Opens an attachment of the panel the way the app does for a click on it (a preview or the system).
    public func open(_ attachment: NoteAttachment) {
        guard let path = attachment.path else { return }
        if let attachmentOpener { attachmentOpener(path) } else { select(path) }
    }

    /// Writes the note a broken link names (next to the note that has the link) and opens it.
    @discardableResult
    public func createNote(for link: OutgoingNoteLink, from note: String) async -> String? {
        guard let spot = link.newNoteSpot(from: note) else { return nil }
        return await createNote(named: spot.name, in: spot.folder)
    }
}
