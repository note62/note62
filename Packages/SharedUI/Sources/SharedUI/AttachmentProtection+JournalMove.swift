import Foundation
import LockKit
import PreviewKit
import VaultKit

// The attachments that only entries of a protected journal use move into the folder of the journal, so that they close
// with it (ADR 0015, docs/16). What is not certain leaves the attachment where it is, encrypted there as before.

extension AttachmentProtectionPlan {
    /// The attachments that move into the folder of a journal.
    public var moving: [String] { exclusive.filter { placements[$0] != nil } }
}

extension AttachmentProtection {
    /// ``planProtection(vault:tree:notes:files:)`` with the places in protected journals. `folder` is the folder that
    /// is about to be protected (its mark may not be there yet).
    static func planLocking(
        vault: Vault, tree: TreeItem, notes: [String], files: [String] = [], folder: String? = nil,
        session: LockSession? = nil
    ) -> AttachmentProtectionPlan {
        var plan = planProtection(vault: vault, tree: tree, notes: notes, files: files)
        let wanted = journalPlaces(for: plan, vault: vault, folder: folder)
        guard !wanted.isEmpty else { return plan }
        let exclusive = Set(plan.exclusive.filter { wanted[$0] != nil })
        let free = movable(exclusive, notes: notes, vault: vault, tree: tree, session: session)
        var names = NamesInUse(tree)
        // A wikilink with the path of the note `pic.png.md` without its extension is that note, not a picture there.
        let notePaths = Set(Self.notes(in: tree) { _ in true }.map { VaultPath.folded(LockedNoteName.stem($0.id)) })
        for (path, journal) in wanted.sorted(by: { $0.key < $1.key }) {
            let moves = exclusive.contains(path)
            guard !moves || free.contains(path), !dependsOnItsFolder(path, in: vault) else { continue }
            let name = names.free(for: path, leaving: moves)
            let place = VaultPath.join(VaultPath.join(journal, AttachmentNaming.folderName), name)
            guard !notePaths.contains(VaultPath.folded(place)), !vault.isExcluded(place, isDirectory: false),
                !vault.isExcluded(LockedAttachment.protectedName(for: place), isDirectory: false),
                (plan.links.filter { $0.value.contains(path) }).keys.allSatisfy({
                    canRedirect(path, to: place, in: $0, vault: vault, tree: tree)
                })
            else { continue }
            names.take(name)
            plan.placements[path] = place
        }
        return plan
    }

    /// The attachments outside a protected journal that all their notes of the plan, entries of that journal, link to,
    /// with the journal. A file that a diagram includes is found by its path and stays.
    private static func journalPlaces(
        for plan: AttachmentProtectionPlan, vault: Vault, folder: String?
    ) -> [String: String] {
        let candidates = Set(plan.exclusive + plan.shared.map(\.path)).subtracting(plan.included)
        guard !candidates.isEmpty else { return [:] }
        let protected = Set(vault.protectedJournals())
        let journals = JournalStore(vault: vault).marks().journals.map(\.path)
            .filter { path in
                protected.contains(path)
                    || folder.map { LockedFolderStorage.isLocked(folder: path, among: [$0]) } ?? false
            }
            .sorted { VaultPath.components($0).count > VaultPath.components($1).count }  // the innermost first
        guard !journals.isEmpty else { return [:] }
        func isIn(_ journal: String, _ paths: [String]) -> Bool {
            paths.allSatisfy { JournalGate.isWithin(JournalGate.comparable($0), JournalGate.comparable(journal)) }
        }
        var owners: [String: [String]] = [:]
        for (note, used) in plan.links { for path in used { owners[path, default: []].append(note) } }
        var result: [String: String] = [:]
        for path in candidates {
            guard let notes = owners[path], let journal = journals.first(where: { isIn($0, notes) }),
                !isIn(journal, [path])
            else { continue }
            result[path] = journal
        }
        return result
    }

    /// Those of `paths` that nothing but `notes` uses. The plan reads only the readable notes; here a locked note, a
    /// diagram and everything that cannot be read count as a user.
    private static func movable(
        _ paths: Set<String>, notes own: [String], vault: Vault, tree: TreeItem, session: LockSession?
    ) -> Set<String> {
        guard !paths.isEmpty else { return [] }
        let context = UsageContext(index: NoteLinkIndex(root: tree), tree: tree, vault: vault, session: session)
        for note in own {
            guard let text = plainText(vault, note), usage(by: text, of: note, in: context).isComplete else {
                return []
            }
        }
        var used = sharedNow(paths: Array(paths), vault: vault, tree: tree, locking: own, session: session)
        if !notes(in: tree, where: { $0.isLocked }).isEmpty {
            guard let session,
                let linked = stillReferenced(vault: vault, tree: tree, releasing: own, session: session)
            else { return [] }
            used.formUnion(linked)
        }
        guard let included = diagramFilesUsing(paths, vault: vault, tree: tree, session: session) else { return [] }
        return paths.subtracting(used).subtracting(included)
    }

    /// A diagram file that includes others finds them from its own folder.
    private static func dependsOnItsFolder(_ path: String, in vault: Vault) -> Bool {
        guard DiagramFile.isDiagram(VaultPath.name(of: path)) else { return false }
        return plainText(vault, path).map(PlantUMLIncludeResolver.mayContainInclude) ?? true
    }

    /// Whether every link of `note` to `path` can be written so that it leads to `place`.
    private static func canRedirect(
        _ path: String, to place: String, in note: String, vault: Vault, tree: TreeItem
    ) -> Bool {
        guard let text = plainText(vault, note) else { return false }
        let index = NoteLinkIndex(root: tree)
        switch redirectedText(text, of: note, tree: tree, renames: [path: place]) {
        case .invalid: return false
        case .unchanged: return stillNeeded([path: place], by: text, of: note, index: index).isEmpty
        case .rewritten(let text): return stillNeeded([path: place], by: text, of: note, index: index).isEmpty
        }
    }

    /// Those of `originals` (path to the place of the copy) that a link of `text` needs: one that names the original. A
    /// wikilink with the bare name finds the copy as soon as the original is gone.
    private static func stillNeeded(
        _ originals: [String: String], by text: String, of note: String, index: NoteLinkIndex
    ) -> Set<String> {
        var needed = Set<String>()
        for link in fileLinks(in: text) {
            guard
                let target = index.resolveAttachment(linkTarget: link.target, isWikilink: link.isWikilink, from: note),
                let copy = originals[target.path]
            else { continue }
            let name = VaultPath.name(of: LockedAttachment.plainPath(of: copy) ?? copy)
            let isBareName = link.isWikilink && VaultPath.folded(link.target) == VaultPath.folded(name)
            if !isBareName { needed.insert(target.path) }
        }
        return needed
    }

    /// Those of `originals` (path as stored to the path of the copy) that can go: no note and no diagram needs them any
    /// more. `nil` when something that may use them cannot be read.
    static func removableOriginals(
        _ originals: [String: String], vault: Vault, tree: TreeItem, session: LockSession?
    ) -> Set<String>? {
        let paths = Set(originals.keys)
        guard !paths.isEmpty else { return [] }
        let index = NoteLinkIndex(root: tree)
        let context = UsageContext(index: index, tree: tree, vault: vault, session: session)
        guard var needed = diagramFilesUsing(paths, vault: vault, tree: tree, session: session) else { return nil }
        for note in notes(in: tree, where: { _ in true }) {
            let text =
                note.isLocked
                ? session.flatMap { lockedText(vault, note.id, session: $0) } : plainText(vault, note.id)
            guard let text else { return nil }
            let used = split(usedBy: text, of: note.id, in: context)
            guard used.isComplete else { return nil }
            needed.formUnion(used.included)
            needed.formUnion(stillNeeded(originals, by: text, of: note.id, index: index))
        }
        return paths.subtracting(needed)
    }
}

/// How many files of the vault have a name (a protected one counts under its plain name).
private struct NamesInUse {
    private var counts: [String: Int] = [:]
    /// The names links find notes by: `![[pic.png]]` is the note `pic.png.md`.
    private var notes: Set<String> = []

    init(_ tree: TreeItem) {
        for child in tree.children {
            if child.isFolder {
                let below = NamesInUse(child)
                counts.merge(below.counts, uniquingKeysWith: +)
                notes.formUnion(below.notes)
            } else {
                take(LockedAttachment.plainName(of: child.name) ?? child.name)
                if child.kind == .note { notes.insert(VaultPath.folded(LockedNoteName.stem(child.name))) }
            }
        }
    }

    mutating func take(_ name: String) { counts[VaultPath.folded(name), default: 0] += 1 }

    /// The name of `path`, or the first free one like it. `leaving`: the file itself goes away, its name is free.
    func free(for path: String, leaving: Bool) -> String {
        let name = VaultPath.name(of: path)
        let own = leaving ? VaultPath.folded(name) : nil
        if own != nil, counts[VaultPath.folded(name), default: 0] <= 1 { return name }
        return AttachmentNaming.firstFree(
            stem: (name as NSString).deletingPathExtension, fileExtension: (name as NSString).pathExtension
        ) { counts[$0] != nil || notes.contains($0) }
    }
}
