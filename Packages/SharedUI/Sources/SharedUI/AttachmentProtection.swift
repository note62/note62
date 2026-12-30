import Foundation
import LockKit
import MarkdownKit
import VaultKit

// Attachments of protected notes (docs/16, "Formát souboru" and "Sdílené přílohy při zamykání"): which attachments a
// note links to, which of them only it uses, and the disk work that encrypts them (and, when protection is removed,
// decrypts them again).
//
// The disk work is the same discipline as for notes: the encrypted file is written first (never over an existing
// file) and checked, the plain file is removed only when it was not changed meanwhile, and nothing goes through a
// temporary plain file or the Trash. It runs off the main thread (see `VaultSession+LockAttachments`).

/// What to do with an attachment that other (plain) notes link to as well when its note is protected.
public enum SharedAttachmentChoice: CaseIterable, Sendable, Equatable {
    /// An encrypted copy for the protected note, whose link is redirected to it (the default). The original stays
    /// readable for the other notes.
    case copy
    /// The protected note keeps linking to the readable attachment.
    case keepReadable
}

/// An attachment that the notes being protected share with other notes.
public struct SharedAttachment: Sendable, Equatable {
    public let path: String
    /// The other (plain) notes that link to it.
    public let notes: [String]
}

/// Why an attachment was not encrypted or decrypted.
public struct AttachmentIssue: Sendable, Equatable {
    public enum Reason: Error, Sendable, Equatable {
        /// Bigger than ``LockedAttachment/maximumPlainSize``: it stays as it is (readable).
        case tooLarge
        case unreadable
        /// The target name exists already; nothing was overwritten.
        case destinationExists
        /// The source changed while it was processed: both files stay.
        case sourceChanged
        /// A protected note that links to it could not be read, so nothing is decrypted.
        case noteUnreadable
        /// Another note started to link to it while the lock ran: it stays readable for that note and is not protected.
        case sharedMeanwhile
        case incompleteInventory  // part of the vault cannot be read: who else uses it is unknown, it stays readable
        case failed
    }

    public let path: String
    public let reason: Reason
}

/// What protecting or unprotecting notes did to their attachments.
public struct AttachmentProtectionReport: Sendable, Equatable {
    /// Attachments encrypted in place (their new paths, `.n62lock`).
    public var protected: [String] = []
    /// Encrypted copies made for a protected note (their paths).
    public var copies: [String] = []
    /// Shared attachments that stay readable because the user chose so (or no copy could be made).
    public var keptReadable: [String] = []
    /// Attachments decrypted again (their new, plain paths).
    public var released: [String] = []
    /// Attachments that moved into the folder of a journal, by their old path (docs/16); their new paths.
    var moved: [String: String] = [:]
    public var issues: [AttachmentIssue] = []

    public init() {}

    var isEmpty: Bool {
        protected.isEmpty && copies.isEmpty && keptReadable.isEmpty && released.isEmpty && issues.isEmpty
    }
}

/// What protecting notes would do to their attachments; shown in the dialog before anything is changed.
public struct AttachmentProtectionPlan: Sendable, Equatable {
    /// Linked only from the notes being protected: encrypted in place.
    public var exclusive: [String] = []
    /// Linked from other notes too.
    public var shared: [SharedAttachment] = []
    /// Files of a folder being protected that only notes outside it use: they stay readable.
    public var usedOutside: [String] = []
    /// Too big to encrypt: they stay readable.
    public var tooLarge: [String] = []
    /// Files each note uses (plain ones only), by the path of the note: the attachments it links to and the files its
    /// PlantUML diagrams include.
    var links: [String: [String]] = [:]
    /// The files of ``links`` that a diagram of a protected note includes (`!include`). A shared one is never copied:
    /// the include keeps reading the original, so it stays readable and is reported.
    var included: Set<String> = []
    /// Where the encrypted file goes in the folder of a protected journal (a plain path), by attachment.
    var placements: [String: String] = [:]

    public init() {}

    public var isEmpty: Bool { exclusive.isEmpty && shared.isEmpty && tooLarge.isEmpty }
}

/// Which protected attachments become plain when notes are unprotected.
struct ReleasePlan: Sendable {
    var release: [String]
    var issues: [AttachmentIssue]
    /// The notes being unprotected that link to each protected attachment: it is released only when all of them
    /// really became plain.
    var owners: [String: [String]]
}

enum AttachmentProtection {
    /// The biggest attachment that is encrypted (``LockedAttachment/maximumPlainSize``); a task-local so that a test
    /// can lower it instead of writing a file of 50 MB.
    @TaskLocal static var sizeLimit = LockedAttachment.maximumPlainSize

    // MARK: Links of a note

    /// A link of a note to something that is not a note, as the planning needs it.
    struct FileLink {
        /// The path as written, without `#fragment`, percent-decoded.
        var target: String
        /// UTF-16 range of the target as written (with the fragment), what a redirect rewrites.
        var targetRange: Range<Int>?
        /// The name is written percent-encoded (Markdown links and definitions), not as it is (wikilinks).
        var percentEncoded: Bool
        /// A wikilink or an embed: the preview resolves it by its own mapping, not as a Markdown path.
        var isWikilink = false
        /// The destination is in the scheme of the preview (`note62://vault/…`, `VaultURL`): `target` is the vault path
        /// it names with a leading `/`, and a redirect rewrites the whole URL.
        var isVaultURL = false
        /// The target is the whole destination, a `#` in it is part of the file name (`photo#1.png`): the preview
        /// resolves the destination of an image so, while the model reads the link target up to the `#`.
        var isWholeDestination = false
        /// The destination of an image (`![](…)`): where both readings name a file, the preview shows the whole one.
        var isImage = false
        /// A definition that images and links share: read two ways, it cannot be rewritten for both.
        var isMixedReference = false
    }

    /// The links of `text` that may point to a file that is not a note: wikilinks, embeds, inline links and images, and
    /// the definitions of reference links (`[pic]: attachments/scan.png`, used by `![scan][pic]`, `![pic][]` and
    /// `[pic]`), also those that span lines. A definition counts whether or not something uses it: reading it as a link errs on the side of
    /// protecting too much, never too little.
    static func fileLinks(in text: String) -> [FileLink] {
        let document = MarkdownDocument(text)
        // Not filtered by the kind of the target (`.geojson`, no extension): the attachments of the vault decide.
        var result = document.links.filter {
            !$0.target.isEmpty && (!$0.isExternal || isVaultURL($0.target)) && !$0.target.hasPrefix("//")
        }.map {
            var file =
                link(target: $0.target, range: $0.targetRange)
                ?? FileLink(
                    target: $0.target, targetRange: $0.targetRange,
                    percentEncoded: $0.kind == .markdown || $0.kind == .image,
                    isWikilink: $0.kind == .wikilink || $0.kind == .embed)
            file.isImage = $0.kind == .image
            file.isMixedReference = $0.kind != .image && $0.isUsedByImage
            return file
        }
        // The model lists the first definition of a label itself; a repeated one (ignored by CommonMark) is still read.
        let known = Set(result.compactMap(\.targetRange))
        result += definitionLinks(in: document).filter { link in link.targetRange.map { !known.contains($0) } ?? true }
        // A link whose parentheses span lines is shown by the renderer but not reported by the line-based model.
        result += multilineLinks(in: document, besides: Set(result.compactMap(\.targetRange)))
        result += protocolRelativeLinks(in: document)
        result += wholeDestinations(of: result + emptyImages(in: document), in: document.text)
        result += vaultURLs(in: document, besides: result.compactMap(\.targetRange))
        return result
    }

    static func isVaultURL(_ target: String) -> Bool { VaultURL.parts(of: target) != nil }

    /// The link for a destination in the scheme of the preview, `nil` for any other.
    static func link(target: String, range: Range<Int>?) -> FileLink? {
        guard let parts = VaultURL.parts(of: target) else { return nil }
        return FileLink(target: "/" + parts.path, targetRange: range, percentEncoded: true, isVaultURL: true)
    }

    /// The attachments `text` (the text of `note`) links to, as stored (a protected one has `.n62lock`), once each.
    static func attachments(in text: String, of note: String, index: NoteLinkIndex, tree: TreeItem) -> [String] {
        var seen = Set<String>()
        return attachmentOccurrences(in: text, of: note, index: index, tree: tree).filter { seen.insert($0).inserted }
    }

    /// The same, one entry for every link (a file linked twice is listed twice): how many links a move has to rewrite.
    static func attachmentOccurrences(
        in text: String, of note: String, index: NoteLinkIndex, tree: TreeItem
    ) -> [String] {
        fileLinks(in: text).compactMap { link in
            guard
                let target = index.resolveAttachment(linkTarget: link.target, isWikilink: link.isWikilink, from: note),
                tree.item(at: target.path)?.kind == .attachment
            else { return nil }
            return target.path
        }
    }

    /// The text of a plain note, or `nil` when it cannot be read.
    static func plainText(_ vault: Vault, _ path: String) -> String? {
        guard let url = try? vault.url(for: path), let data = try? Data(contentsOf: url) else { return nil }
        return NoteText.decode(data)
    }

    /// The text of a protected note, or `nil` when it cannot be opened with `session`.
    static func lockedText(_ vault: Vault, _ path: String, session: LockSession) -> String? {
        guard let url = try? vault.url(for: path), let data = try? Data(contentsOf: url),
            let plain = try? session.decrypt(data)
        else { return nil }
        return NoteText.decode(plain)
    }

    /// What reading a locked text with a limit on its content gives.
    enum LockedRead: Equatable {
        case text(String)
        case tooLarge
        case unreadable
    }

    /// The text of the locked file `path`, at most `maxBytes` of content. The limit is for the content: the container is
    /// bigger (Base64, tag, header), so before reading it is only bounded roughly and the decrypted bytes decide.
    static func lockedText(_ vault: Vault, _ path: String, session: LockSession, maxBytes: Int) -> LockedRead {
        guard let size = size(of: path, in: vault) else { return .unreadable }
        guard size <= LockedFile.maximumContainerSize(forPlainSize: maxBytes) else { return .tooLarge }
        guard let url = try? vault.url(for: path), let data = try? Data(contentsOf: url),
            let plain = try? session.decrypt(data)
        else { return .unreadable }
        guard plain.count <= maxBytes else { return .tooLarge }
        return NoteText.decode(plain).map { .text($0) } ?? .unreadable
    }

    static func notes(in tree: TreeItem, where matches: (TreeItem) -> Bool) -> [TreeItem] {
        tree.children.flatMap { child -> [TreeItem] in
            if child.isFolder { return notes(in: child, where: matches) }
            return child.kind == .note && matches(child) ? [child] : []
        }
    }

    // MARK: Planning

    /// What protecting `notes` does to the attachments they link to. Reads the notes (they are plain and saved) and
    /// the other plain notes of the vault, never a protected one. `files` are protected for their own sake (all files of
    /// a protected folder, a file that arrived in one), whether a note links to them or not.
    static func planProtection(
        vault: Vault, tree: TreeItem, notes: [String], files: [String] = []
    ) -> AttachmentProtectionPlan {
        var plan = AttachmentProtectionPlan()
        let index = NoteLinkIndex(root: tree)
        let used = UsageContext(index: index, tree: tree, vault: vault, session: nil)
        let protecting = Set(notes.map(VaultPath.normalized))
        var all = Set<String>()
        for note in notes {
            guard let text = plainText(vault, note) else { continue }
            let context = UsageContext(index: index, tree: tree, vault: vault, session: nil)
            let used = split(usedBy: text, of: note, in: context)
            let found = (used.linked + used.included).filter { !LockedAttachment.isProtected(VaultPath.name(of: $0)) }
            if !found.isEmpty { plan.links[note] = found }
            plan.included.formUnion(used.included.filter(found.contains))
            all.formUnion(found)
        }
        let linked = all
        all.formUnion(files)
        guard !all.isEmpty else { return plan }
        var sharedWith: [String: [String]] = [:]
        let others = Self.notes(in: tree, where: { !$0.isLocked && !protecting.contains(VaultPath.normalized($0.id)) })
        // A note that cannot be read may link to anything: no attachment is exclusive then (the dialog asks).
        var unreadable: [String] = []
        for other in others {
            guard let text = plainText(vault, other.id) else {
                unreadable.append(other.id)
                continue
            }
            for path in filesUsed(by: text, of: other.id, in: used) where all.contains(path) {
                sharedWith[path, default: []].append(other.id)
            }
        }
        if !unreadable.isEmpty { for path in all { sharedWith[path, default: []].append(contentsOf: unreadable) } }
        for path in all.sorted() {
            if size(of: path, in: vault).map({ $0 > sizeLimit }) ?? false {
                plan.tooLarge.append(path)
            } else if let others = sharedWith[path] {
                // No protected note links to it: there is nothing to make a copy for.
                if linked.contains(path) {
                    plan.shared.append(SharedAttachment(path: path, notes: others.sorted()))
                } else {
                    plan.usedOutside.append(path)
                }
            } else {
                plan.exclusive.append(path)
            }
        }
        return plan
    }

    /// The files under `folder` that are not notes and not encrypted yet.
    static func readableFiles(in folder: String?, of tree: TreeItem) -> [String] {
        guard let folder, let item = tree.item(at: folder) else { return [] }
        return files(in: item) { !$0.isProtectedAttachment }
    }

    /// The files under `folder` that are stored encrypted and are not notes.
    static func protectedFiles(in folder: String?, of tree: TreeItem) -> [String] {
        guard let folder, let item = tree.item(at: folder) else { return [] }
        return files(in: item) { $0.isProtectedAttachment }
    }

    private static func files(in folder: TreeItem, where matches: (TreeItem) -> Bool) -> [String] {
        folder.children.flatMap { child -> [String] in
            if child.isFolder { return files(in: child, where: matches) }
            return child.isAttachment && matches(child) ? [child.id] : []
        }
    }

    /// Whether `note` still links to nothing that `plan` did not cover: a link added after the plan was made would
    /// leave its attachment readable next to an encrypted note. Links that were redirected to an encrypted copy do
    /// not count (they are protected names). `tree` is the vault as it is now, not the one of the plan. An unreadable note is left to the encryption itself.
    static func note(_ note: String, isCoveredBy plan: AttachmentProtectionPlan, vault: Vault, tree: TreeItem) -> Bool {
        guard let text = plainText(vault, note) else { return true }
        let planned = Set(plan.links[note] ?? [])
        let index = NoteLinkIndex(root: tree)
        let used = split(usedBy: text, of: note, in: UsageContext(index: index, tree: tree, vault: vault, session: nil))
        let unprotected = { (path: String) in !LockedAttachment.isProtected(VaultPath.name(of: path)) }
        let included = used.included.filter(unprotected)
        // An include of a file the plan only knew as linked is not covered either: its copy would redirect the link,
        // and the include would keep reading the readable original.
        return Set(used.linked.filter(unprotected) + included).isSubset(of: planned)
            && Set(included).isSubset(of: plan.included)
    }

    /// The protected attachments that become plain again when `notes` (protected, `session` is unlocked) are
    /// unprotected: the ones they link to that no other protected note links to. When another protected note cannot
    /// be read nothing is released (it may link to them), and it is reported.
    static func planRelease(
        vault: Vault, tree: TreeItem, notes: [String], session: LockSession, folder: String? = nil
    ) -> ReleasePlan {
        let index = NoteLinkIndex(root: tree)
        let used = UsageContext(index: index, tree: tree, vault: vault, session: session)
        let releasing = Set(notes.map(VaultPath.normalized))
        var candidates = Set<String>()
        var issues: [AttachmentIssue] = []
        var owners: [String: [String]] = [:]
        var unreadable = false
        for note in notes {
            guard let text = lockedText(vault, note, session: session) else {
                issues.append(AttachmentIssue(path: note, reason: .noteUnreadable))
                unreadable = true
                continue
            }
            let found = filesUsed(by: text, of: note, in: used)
                .filter { LockedAttachment.isProtected(VaultPath.name(of: $0)) }
            candidates.formUnion(found)
            for path in found { owners[path, default: []].append(note) }
        }
        // Every encrypted file of a folder whose protection is removed, whether a note links to it or not.
        candidates.formUnion(protectedFiles(in: folder, of: tree))
        // A note of the batch that cannot be read may link to any of them and stays protected: nothing is released.
        candidates = outsideProtectedFolders(candidates, vault: vault)
        guard !candidates.isEmpty, !unreadable else { return ReleasePlan(release: [], issues: issues, owners: owners) }
        for other in Self.notes(in: tree, where: { $0.isLocked && !releasing.contains(VaultPath.normalized($0.id)) }) {
            guard let text = lockedText(vault, other.id, session: session) else {
                issues.append(AttachmentIssue(path: other.id, reason: .noteUnreadable))
                return ReleasePlan(release: [], issues: issues, owners: owners)
            }
            candidates.subtract(
                filesUsed(by: text, of: other.id, in: used))
        }
        return ReleasePlan(release: candidates.sorted(), issues: issues, owners: owners)
    }

    /// The protected attachments that no protected note links to: what is left encrypted after a batch with a note
    /// that could not be read (docs/16). Every protected note is read; when one cannot be read nothing is offered, as
    /// it may link to any of them.
    static func planOrphans(vault: Vault, tree: TreeItem, session: LockSession) -> ReleasePlan {
        var candidates = outsideProtectedFolders(Set(tree.protectedAttachmentPaths), vault: vault)
        guard !candidates.isEmpty else { return ReleasePlan(release: [], issues: [], owners: [:]) }
        let index = NoteLinkIndex(root: tree)
        let used = UsageContext(index: index, tree: tree, vault: vault, session: session)
        for note in Self.notes(in: tree, where: { $0.isLocked }) {
            guard let text = lockedText(vault, note.id, session: session) else {
                return ReleasePlan(
                    release: [], issues: [AttachmentIssue(path: note.id, reason: .noteUnreadable)], owners: [:])
            }
            candidates.subtract(filesUsed(by: text, of: note.id, in: used))
        }
        return ReleasePlan(release: candidates.sorted(), issues: [], owners: [:])
    }

    /// The attachments of `paths` that a readable note outside `locking` links to now: what the plan took for used
    /// only by the notes being protected may have got another user since. A note that cannot be read may link to
    /// anything, so then all of them count as shared (the attachment stays readable, never the other way round).
    ///
    /// With the unlocked `session` the protected files that diagrams include are read too, through any depth (a
    /// readable note that includes a protected `wrapper.puml`, which includes a protected `common.puml`, uses both).
    static func sharedNow(
        paths: [String], vault: Vault, tree: TreeItem, locking: [String], session: LockSession? = nil
    ) -> Set<String> {
        guard !paths.isEmpty else { return [] }
        let index = NoteLinkIndex(root: tree)
        let used = UsageContext(index: index, tree: tree, vault: vault, session: session)
        let own = Set(locking.map(VaultPath.normalized))
        let wanted = Set(paths)
        var shared = Set<String>()
        for other in notes(in: tree, where: { !$0.isLocked && !own.contains(VaultPath.normalized($0.id)) }) {
            guard let text = plainText(vault, other.id) else { return wanted }
            // What a diagram of the note includes may be unknown: then it may use any of them.
            let usage = usage(by: text, of: other.id, in: used)
            guard usage.isComplete else { return wanted }
            shared.formUnion(usage.files.filter(wanted.contains))
        }
        return shared
    }

    /// The protected attachments that a protected note outside `releasing` links to now (a link added after the
    /// release was planned), or `nil` when such a note cannot be read: then nothing may be released.
    static func stillReferenced(
        vault: Vault, tree: TreeItem, releasing: [String], session: LockSession
    ) -> Set<String>? {
        let index = NoteLinkIndex(root: tree)
        let used = UsageContext(index: index, tree: tree, vault: vault, session: session)
        let own = Set(releasing.map(VaultPath.normalized))
        var linked = Set<String>()
        for other in notes(in: tree, where: { $0.isLocked && !own.contains(VaultPath.normalized($0.id)) }) {
            guard let text = lockedText(vault, other.id, session: session) else { return nil }
            let usage = usage(by: text, of: other.id, in: used)
            guard usage.isComplete else { return nil }
            linked.formUnion(usage.files)
        }
        return linked
    }

    /// The files of `wanted` that a diagram file of the vault (`flow.puml`, also a protected one) includes, through any
    /// depth, or `nil` when such a file cannot be read (it may include anything). A diagram file is no note and no one
    /// links to its includes, yet its diagram depends on them. The same rules as for notes (``filesUsed(by:of:in:)``).
    static func diagramFilesUsing(
        _ wanted: Set<String>, vault: Vault, tree: TreeItem, session: LockSession?
    ) -> Set<String>? {
        var found = Set<String>()
        func walk(_ folder: TreeItem) -> Bool {
            for item in folder.children {
                if item.isFolder {
                    if !walk(item) { return false }
                    continue
                }
                guard item.kind == .attachment,
                    DiagramFile.isDiagram(LockedAttachment.plainName(of: item.name) ?? item.name)
                else { continue }
                let text =
                    LockedAttachment.isProtected(item.name)
                    ? session.flatMap { lockedText(vault, item.id, session: $0) } : plainText(vault, item.id)
                guard let text else { return false }
                let plainPath =
                    LockedAttachment.isProtected(item.name)
                    ? String(item.id.dropLast(Vault.lockedSuffix.count)) : item.id
                let includes = includes(ofFileAt: plainPath, text: text, tree: tree, vault: vault, session: session)
                guard includes.isComplete else { return false }
                found.formUnion(includes.files.filter(wanted.contains))
            }
            return true
        }
        return walk(tree) ? found : nil
    }

    /// What a folder that stays protected holds is never released on behalf of a note.
    private static func outsideProtectedFolders(_ paths: Set<String>, vault: Vault) -> Set<String> {
        let parents = Set(paths.map(VaultPath.parent))
        let protection = FolderProtection(vault: vault).marks().resolved(among: parents)
        return paths.filter {
            let parent = VaultPath.parent(of: $0)
            return !LockedFolderStorage.isLocked(folder: parent, among: protection.folders)
                && (!protection.isUnclear || parent.isEmpty)
        }
    }

    static func size(of path: String, in vault: Vault) -> Int? {
        guard let url = try? vault.url(for: path),
            let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        else { return nil }
        return (attributes[.size] as? NSNumber)?.intValue
    }

    // MARK: Disk work

    /// `photo.jpg` becomes `photo.jpg.n62lock`: the encrypted file is written (never over another one) and checked,
    /// and only then the plain file is removed. Needs the public key; with an unlocked `session` the encrypted file
    /// is also decrypted and compared with the original.
    static func encryptInPlace(
        vault: Vault, path: String, key: LockPublicKey, session: LockSession?
    ) -> Result<String, AttachmentIssue.Reason> {
        guard let source = regularFile(vault, path) else { return .failure(.unreadable) }
        guard let bytes = size(of: path, in: vault), bytes <= sizeLimit else {
            return .failure(.tooLarge)
        }
        guard let plain = try? Data(contentsOf: source) else { return .failure(.unreadable) }
        let lockedPath = LockedAttachment.protectedName(for: path)
        if let failure = publishEncrypted(plain, at: lockedPath, vault: vault, key: key, session: session) {
            return .failure(failure)
        }
        guard (try? Data(contentsOf: source)) == plain else { return .failure(.sourceChanged) }
        do { try FileManager.default.removeItem(at: source) } catch { return .failure(.failed) }
        return .success(lockedPath)
    }

    /// An encrypted copy of `path` named `copyName` (``place(_:for:)``, a plain name); the original stays.
    /// Returns the path of the protected copy.
    static func encryptCopy(
        vault: Vault, path: String, copyName: String, key: LockPublicKey, session: LockSession?
    ) -> Result<String, AttachmentIssue.Reason> {
        guard let source = regularFile(vault, path) else { return .failure(.unreadable) }
        guard let bytes = size(of: path, in: vault), bytes <= sizeLimit else {
            return .failure(.tooLarge)
        }
        guard let plain = try? Data(contentsOf: source) else { return .failure(.unreadable) }
        let copyPath = LockedAttachment.protectedName(for: place(copyName, for: path))
        if let failure = publishEncrypted(plain, at: copyPath, vault: vault, key: key, session: session) {
            return .failure(failure)
        }
        return .success(copyPath)
    }

    /// Writes the encrypted `plain` to `path` (exclusively) and checks it. `nil` on success. On a failed check the
    /// file that was written is removed again (it is ours, it did not exist before).
    private static func publishEncrypted(
        _ plain: Data, at path: String, vault: Vault, key: LockPublicKey, session: LockSession?
    ) -> AttachmentIssue.Reason? {
        guard let encrypted = try? LockedFile.encrypt(plain, to: key) else { return .failed }
        do { try vault.createFile(encrypted, at: path) } catch VaultError.alreadyExists {
            return .destinationExists
        } catch {
            return .failed
        }
        guard let url = try? vault.url(for: path), (try? Data(contentsOf: url)) == encrypted,
            (try? LockedFile.keyID(of: encrypted)) == key.kid
        else {
            discard(path, in: vault)
            return .failed
        }
        PublishWitness.published(path, in: vault)
        // The private key is there only in an unlocked session: then the whole round trip is checked.
        if let session, let opened = try? session.decrypt(encrypted), opened != plain {
            discard(path, in: vault)
            return .failed
        }
        return nil
    }

    /// `photo.jpg.n62lock` becomes `photo.jpg` (never over an existing file), and the encrypted file is removed.
    /// The encrypted file is held in the lock gate from reading to removal: a download that would replace it
    /// meanwhile is refused (and tried again later), so a newer revision is never removed unread. Off the main thread.
    static func decryptInPlace(
        vault: Vault, path: String, session: LockSession
    ) -> Result<String, AttachmentIssue.Reason> {
        vault.lockGate.begin([path])
        defer { vault.lockGate.end([path]) }
        vault.lockGate.waitForWriters(of: [path])
        return decryptHeld(vault: vault, path: path, session: session)
    }

    private static func decryptHeld(
        vault: Vault, path: String, session: LockSession
    ) -> Result<String, AttachmentIssue.Reason> {
        guard let plainPath = LockedAttachment.plainPath(of: path), let source = regularFile(vault, path),
            let locked = try? Data(contentsOf: source)
        else { return .failure(.unreadable) }
        guard let plain = try? session.decrypt(locked) else { return .failure(.failed) }
        do { try vault.createFile(plain, at: plainPath) } catch VaultError.alreadyExists {
            return .failure(.destinationExists)
        } catch { return .failure(.failed) }
        guard let url = try? vault.url(for: plainPath), (try? Data(contentsOf: url)) == plain else {
            discard(plainPath, in: vault)
            return .failure(.failed)
        }
        PublishWitness.published(plainPath, in: vault)
        guard (try? Data(contentsOf: source)) == locked else { return .failure(.sourceChanged) }
        do { try FileManager.default.removeItem(at: source) } catch { return .failure(.failed) }
        return .success(plainPath)
    }

    /// The decrypted bytes of a protected attachment.
    static func decrypted(vault: Vault, path: String, session: LockSession) -> Data? {
        guard let source = regularFile(vault, path), let locked = try? Data(contentsOf: source) else { return nil }
        return try? session.decrypt(locked)
    }

    private static func discard(_ path: String, in vault: Vault) {
        if let url = try? vault.url(for: path) { try? FileManager.default.removeItem(at: url) }
    }

    /// A regular file inside the vault (not a link, not a folder).
    static func regularFile(_ vault: Vault, _ path: String) -> URL? {
        guard let url = try? vault.url(for: path),
            (try? FileManager.default.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType == .typeRegular
        else { return nil }
        return url
    }
}

extension TreeItem {
    /// The paths of the protected attachments (`….n62lock` files that are not notes) in the tree.
    fileprivate var protectedAttachmentPaths: [String] {
        children.flatMap { child -> [String] in
            if child.isFolder { return child.protectedAttachmentPaths }
            return child.isProtectedAttachment ? [child.id] : []
        }
    }
}
