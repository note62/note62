import EditorKit
import Foundation
import LockKit
import VaultKit

/// Where the links of a note point, from the tree and the aliases of the notes as they were when it was made. It is a
/// value that holds no reference to the session, so a panel can resolve many links off the main thread.
struct LinkResolver: Sendable {
    let index: NoteLinkIndex
    /// Aliases (folded) to the notes that have them.
    let aliases: [String: [String]]

    /// What a link in the note `note` points to: a path (with `isAmbiguous` when several notes are as near), or
    /// `nil` when it points nowhere.
    func resolve(_ link: EditorLink, from note: String) -> NoteLinkTarget? {
        switch link.kind {
        case .wikilink, .embed:
            let name = link.target
            if name.isEmpty { return NoteLinkTarget(path: note) }  // `[[#Heading]]`: this note
            let hasExtension = !(name as NSString).pathExtension.isEmpty && !name.lowercased().hasSuffix(".md")
            if link.kind == .embed || hasExtension, let file = index.resolveAttachment(name, from: note) {
                return file
            }
            if let found = index.resolve(name, from: note) { return found }
            let aliased = aliases[VaultPath.folded(name)] ?? []
            if aliased.count == 1 { return NoteLinkTarget(path: aliased[0]) }
            if let nearest = aliased.first { return NoteLinkTarget(path: nearest, isAmbiguous: true) }
            return nil
        case .markdown, .image:
            guard let path = VaultSession.relativePath(link.target, from: note) else { return nil }
            // `.n62lock`: the same file when it is a protected attachment (docs/16).
            for candidate in [path, path + ".md", LockedAttachment.protectedName(for: path)] {
                if let item = index.item(at: candidate) { return NoteLinkTarget(path: item.id) }
            }
            return nil
        }
    }
}
