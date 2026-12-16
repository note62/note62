import EditorKit
import Foundation
import LockKit
import MarkdownKit
import VaultKit

// The Links and Attachments tabs of the right panel (docs/09): what the open note links to and embeds. The data is
// computed from the text of the open note (not from the index), so it matches unsaved changes too. The views only show it.

/// A link of the note to another note (`[[Note#Heading]]`, `[text](Note.md)`, `![[Note]]`), the same target merged.
public struct OutgoingNoteLink: Identifiable, Hashable, Sendable {
    public var id: String { key }
    let key: String
    /// The name of the note (the file name without the extension); for a link that points nowhere the target as written.
    public let title: String
    /// The path of the note in the vault, `nil` when the link points nowhere.
    public let path: String?
    /// `#Heading` and `#^id` of the link, without the signs.
    public let heading: String?
    public let blockID: String?
    /// The target as written (without `#…`): what a new note is named after.
    public let written: String
    /// Several notes are as near as the target.
    public let isAmbiguous: Bool
    /// The 0-based line of the first link of this kind.
    public let line: Int
    /// How many times the note links to this target.
    public let count: Int

    /// The target does not exist.
    public var isBroken: Bool { path == nil }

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
        let written = url.hasPrefix("//") ? "https:" + url : url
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
    /// 1, 2, ... for a Mermaid block of the note (in the order of the text), `nil` for a file.
    public let blockNumber: Int?
    public let line: Int
    public let count: Int

    public var isDiagramBlock: Bool { blockNumber != nil }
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

    /// Splits the links of `text` (the note at `note`) into links to notes, to the web and to files. `resolve` says
    /// where a link points (`nil`: nowhere), `item` finds a path in the tree of the vault. A link to the note itself
    /// (`[[#Heading]]`) is not listed. The same target is one entry with a count.
    public static func make(
        text: String, note: String, resolve: (EditorLink) -> NoteLinkTarget?, item: (String) -> TreeItem?
    ) -> NoteReferences {
        let document = MarkdownDocument(text)
        var builder = Builder()
        let own = VaultPath.normalized(note)
        for link in document.links {
            if link.isExternal {
                builder.addWeb(link)
                continue
            }
            let editorLink = EditorLink(
                kind: Self.editorKind(link.kind), range: NSRange(location: 0, length: 0), target: link.target,
                heading: link.heading, blockID: link.blockID)
            if link.target.isEmpty { continue }
            let resolved = resolve(editorLink)
            let found = resolved.flatMap { item($0.path) }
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
        var number = 0
        for block in document.codeBlocks where block.kind == .mermaid {
            number += 1
            let first = block.content.split(separator: "\n", omittingEmptySubsequences: true)
                .first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            builder.attachments.append(
                NoteAttachment(
                    key: "block|\(number)", group: .diagram,
                    name: first.map { $0.trimmingCharacters(in: .whitespaces) } ?? "", path: nil,
                    blockNumber: number, line: block.location.line, count: 1))
        }
        return NoteReferences(notes: builder.notes, web: builder.web, attachments: builder.attachments)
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
            let target = item.map { VaultPath.folded($0.id) } ?? "?" + link.noteReference.lowercased()
            let key = "note|\(target)|\(heading?.lowercased() ?? "")|\(block ?? "")"
            if let at = noteIndex[key] {
                let old = notes[at]
                notes[at] = OutgoingNoteLink(
                    key: key, title: old.title, path: old.path, heading: old.heading, blockID: old.blockID,
                    written: old.written, isAmbiguous: old.isAmbiguous, line: old.line, count: old.count + 1)
                return
            }
            let title = item.map { Self.noteTitle($0) } ?? (link.noteReference as NSString).lastPathComponent
            noteIndex[key] = notes.count
            notes.append(
                OutgoingNoteLink(
                    key: key, title: title, path: item?.id, heading: heading, blockID: block,
                    written: link.noteReference, isAmbiguous: ambiguous, line: link.location.line, count: 1))
        }

        mutating func addWeb(_ link: Link) {
            let url = link.target
            if let at = webIndex[url] {
                let old = web[at]
                web[at] = WebLink(
                    url: url, label: old.label ?? link.text, domain: old.domain, line: old.line, count: old.count + 1)
                return
            }
            webIndex[url] = web.count
            web.append(
                WebLink(url: url, label: link.text, domain: WebDomain.of(url), line: link.location.line, count: 1))
        }

        mutating func addAttachment(_ link: Link, item: TreeItem?) {
            let key = "file|" + (item.map { VaultPath.folded($0.id) } ?? "?" + link.target.lowercased())
            if let at = attachmentIndex[key] {
                let old = attachments[at]
                attachments[at] = NoteAttachment(
                    key: key, group: old.group, name: old.name, path: old.path, blockNumber: nil, line: old.line,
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
                    key: key, group: group, name: name, path: item?.id, blockNumber: nil, line: link.location.line,
                    count: 1))
        }

        private static func noteTitle(_ item: TreeItem) -> String {
            (LockedNoteName.stem(item.name) as NSString).lastPathComponent
        }
    }

    /// Where a note for a link that points nowhere goes: the folder of the note that has the link, plus the folders
    /// the link names (`[[Folder/Name]]`), and the name of the new note.
    public static func newNoteSpot(for written: String, from note: String) -> (folder: String, name: String) {
        let parts = written.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        let name = parts.last ?? written
        let base = VaultPath.parent(of: note)
        let named = parts.dropLast().joined(separator: "/")
        let folder = named.isEmpty ? base : VaultPath.join(base, named)
        return (folder, name)
    }
}

/// The host of an address for the list of external links.
enum WebDomain {
    static func of(_ address: String) -> String {
        let text = address.hasPrefix("//") ? "https:" + address : address
        if text.lowercased().hasPrefix("mailto:") {
            let rest = text.dropFirst("mailto:".count)
            return String(rest.prefix { $0 != "?" })
        }
        guard let host = URLComponents(string: text)?.host?.lowercased(), !host.isEmpty else { return address }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
}

extension VaultSession {
    /// The links, the addresses and the files of the text of the open note (`text`, which may not be saved yet).
    public func noteReferences(forText text: String, note: String) -> NoteReferences {
        NoteReferences.make(
            text: text, note: note, resolve: { [self] in resolve($0, from: note) },
            item: { [root] in root.item(at: $0) })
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
        let spot = NoteReferences.newNoteSpot(for: link.written, from: note)
        return await createNote(named: spot.name, in: spot.folder)
    }
}
