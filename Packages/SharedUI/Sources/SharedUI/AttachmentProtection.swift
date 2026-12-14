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
public enum SharedAttachmentChoice: Sendable, Equatable {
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
    /// Too big to encrypt: they stay readable.
    public var tooLarge: [String] = []
    /// Attachments each note links to (plain ones only), by the path of the note.
    var links: [String: [String]] = [:]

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
    }

    /// The links of `text` that may point to a file that is not a note: wikilinks, embeds, inline links and images, and
    /// the definitions of reference links (`[pic]: attachments/scan.png`, used by `![scan][pic]`, `![pic][]` and
    /// `[pic]`), also those that span lines. A definition counts whether or not something uses it: reading it as a link errs on the side of
    /// protecting too much, never too little.
    static func fileLinks(in text: String) -> [FileLink] {
        let document = MarkdownDocument(text)
        // Not filtered by the kind of the target: the Markdown model takes a name with a long extension (`.geojson`)
        // or none for a note. The callers resolve a link against the attachments of the vault, which decides.
        var result = document.links.filter { !$0.target.isEmpty && (!$0.isExternal || isVaultURL($0.target)) }.map {
            link(target: $0.target, range: $0.targetRange)
                ?? FileLink(
                    target: $0.target, targetRange: $0.targetRange,
                    percentEncoded: $0.kind == .markdown || $0.kind == .image,
                    isWikilink: $0.kind == .wikilink || $0.kind == .embed)
        }
        // The model lists the first definition of a label itself; a repeated one (ignored by CommonMark) is still read.
        let known = Set(result.compactMap(\.targetRange))
        result += definitionLinks(in: document).filter { link in link.targetRange.map { !known.contains($0) } ?? true }
        // A link whose parentheses span lines (`![photo](`, the path, `)`) is shown by the renderer but not reported
        // by the line-based model: read apart, so that no attachment a note shows escapes the protection.
        let seen = Set(result.compactMap(\.targetRange))
        result += document.inlineDestinations.filter { !seen.contains($0.range) }.map {
            link(target: $0.target, range: $0.range)
                ?? FileLink(target: $0.target, targetRange: $0.range, percentEncoded: true)
        }
        result += vaultURLs(in: document, besides: result.compactMap(\.targetRange))
        return result
    }

    private static func isVaultURL(_ target: String) -> Bool { VaultURL.parts(of: target) != nil }

    /// The link for a destination in the scheme of the preview, `nil` for any other.
    private static func link(target: String, range: Range<Int>?) -> FileLink? {
        guard let parts = VaultURL.parts(of: target) else { return nil }
        return FileLink(target: "/" + parts.path, targetRange: range, percentEncoded: true, isVaultURL: true)
    }

    /// Every URL in the scheme of the preview that is written anywhere else in the text (an attribute of raw HTML:
    /// `<img src="note62://vault/…">`, `url(…)` of a style): the preview serves the file whatever shows it. Code and
    /// comments are left out, a destination that was read already is not listed twice.
    private static func vaultURLs(in document: MarkdownDocument, besides known: [Range<Int>]) -> [FileLink] {
        let text = document.text
        guard text.localizedCaseInsensitiveContains("note62://"),
            let pattern = try? NSRegularExpression(pattern: "note62://[^\\s\"'<>)\\]]+", options: .caseInsensitive)
        else { return [] }
        let hidden = (document.codeBlocks.map(\.location.range) + document.comments.map(\.location.range))
        let source = text as NSString
        var result: [FileLink] = []
        for match in pattern.matches(in: text, range: NSRange(location: 0, length: source.length)) {
            let range = match.range.location..<(match.range.location + match.range.length)
            guard !known.contains(where: { $0.contains(range.lowerBound) && $0.upperBound >= range.upperBound }),
                !hidden.contains(where: { $0.lowerBound <= range.lowerBound && range.lowerBound < $0.upperBound }),
                let found = link(
                    target: VaultURL.decodingHTMLReferences(source.substring(with: match.range)), range: range)
            else { continue }
            result.append(found)
        }
        return result
    }

    /// The destinations of the link definitions of `document` that are files of the vault.
    private static func definitionLinks(in document: MarkdownDocument) -> [FileLink] {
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
            if let vault = link(target: written, range: destination.range) {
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

    /// The attachments `text` (the text of `note`) links to, as stored (a protected one has `.n62lock`), once each.
    static func attachments(in text: String, of note: String, index: NoteLinkIndex, tree: TreeItem) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for link in fileLinks(in: text) {
            guard
                let target = index.resolveAttachment(linkTarget: link.target, isWikilink: link.isWikilink, from: note),
                tree.item(at: target.path)?.kind == .attachment, seen.insert(target.path).inserted
            else { continue }
            result.append(target.path)
        }
        return result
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

    static func notes(in tree: TreeItem, where matches: (TreeItem) -> Bool) -> [TreeItem] {
        tree.children.flatMap { child -> [TreeItem] in
            if child.isFolder { return notes(in: child, where: matches) }
            return child.kind == .note && matches(child) ? [child] : []
        }
    }

    // MARK: Planning

    /// What protecting `notes` does to the attachments they link to. Reads the notes (they are plain and saved) and
    /// the other plain notes of the vault, never a protected one.
    static func planProtection(vault: Vault, tree: TreeItem, notes: [String]) -> AttachmentProtectionPlan {
        var plan = AttachmentProtectionPlan()
        let index = NoteLinkIndex(root: tree)
        let protecting = Set(notes.map(VaultPath.normalized))
        var all = Set<String>()
        for note in notes {
            guard let text = plainText(vault, note) else { continue }
            let found = attachments(in: text, of: note, index: index, tree: tree)
                .filter { !LockedAttachment.isProtected(VaultPath.name(of: $0)) }
            if !found.isEmpty { plan.links[note] = found }
            all.formUnion(found)
        }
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
            for path in attachments(in: text, of: other.id, index: index, tree: tree) where all.contains(path) {
                sharedWith[path, default: []].append(other.id)
            }
        }
        if !unreadable.isEmpty { for path in all { sharedWith[path, default: []].append(contentsOf: unreadable) } }
        for path in all.sorted() {
            if size(of: path, in: vault).map({ $0 > sizeLimit }) ?? false {
                plan.tooLarge.append(path)
            } else if let others = sharedWith[path] {
                plan.shared.append(SharedAttachment(path: path, notes: others.sorted()))
            } else {
                plan.exclusive.append(path)
            }
        }
        return plan
    }

    /// Whether `note` still links to nothing that `plan` did not cover: a link added after the plan was made would
    /// leave its attachment readable next to an encrypted note. Links that were redirected to an encrypted copy do
    /// not count (they are protected names). `tree` is the vault as it is now, not the one of the plan. An unreadable note is left to the encryption itself.
    static func note(_ note: String, isCoveredBy plan: AttachmentProtectionPlan, vault: Vault, tree: TreeItem) -> Bool {
        guard let text = plainText(vault, note) else { return true }
        let planned = Set(plan.links[note] ?? [])
        let current = attachments(in: text, of: note, index: NoteLinkIndex(root: tree), tree: tree)
            .filter { !LockedAttachment.isProtected(VaultPath.name(of: $0)) }
        return Set(current).isSubset(of: planned)
    }

    /// The protected attachments that become plain again when `notes` (protected, `session` is unlocked) are
    /// unprotected: the ones they link to that no other protected note links to. When another protected note cannot
    /// be read nothing is released (it may link to them), and it is reported.
    static func planRelease(
        vault: Vault, tree: TreeItem, notes: [String], session: LockSession
    ) -> ReleasePlan {
        let index = NoteLinkIndex(root: tree)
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
            let found = attachments(in: text, of: note, index: index, tree: tree)
                .filter { LockedAttachment.isProtected(VaultPath.name(of: $0)) }
            candidates.formUnion(found)
            for path in found { owners[path, default: []].append(note) }
        }
        // A note of the batch that cannot be read may link to any of them and stays protected: nothing is released.
        guard !candidates.isEmpty, !unreadable else { return ReleasePlan(release: [], issues: issues, owners: owners) }
        for other in Self.notes(in: tree, where: { $0.isLocked && !releasing.contains(VaultPath.normalized($0.id)) }) {
            guard let text = lockedText(vault, other.id, session: session) else {
                issues.append(AttachmentIssue(path: other.id, reason: .noteUnreadable))
                return ReleasePlan(release: [], issues: issues, owners: owners)
            }
            candidates.subtract(attachments(in: text, of: other.id, index: index, tree: tree))
        }
        return ReleasePlan(release: candidates.sorted(), issues: issues, owners: owners)
    }

    /// The attachments of `paths` that a readable note outside `locking` links to now: what the plan took for used
    /// only by the notes being protected may have got another user since. A note that cannot be read may link to
    /// anything, so then all of them count as shared (the attachment stays readable, never the other way round).
    static func sharedNow(paths: [String], vault: Vault, tree: TreeItem, locking: [String]) -> Set<String> {
        guard !paths.isEmpty else { return [] }
        let index = NoteLinkIndex(root: tree)
        let own = Set(locking.map(VaultPath.normalized))
        let wanted = Set(paths)
        var shared = Set<String>()
        for other in notes(in: tree, where: { !$0.isLocked && !own.contains(VaultPath.normalized($0.id)) }) {
            guard let text = plainText(vault, other.id) else { return wanted }
            shared.formUnion(attachments(in: text, of: other.id, index: index, tree: tree).filter(wanted.contains))
        }
        return shared
    }

    /// The protected attachments that a protected note outside `releasing` links to now (a link added after the
    /// release was planned), or `nil` when such a note cannot be read: then nothing may be released.
    static func stillReferenced(
        vault: Vault, tree: TreeItem, releasing: [String], session: LockSession
    ) -> Set<String>? {
        let index = NoteLinkIndex(root: tree)
        let own = Set(releasing.map(VaultPath.normalized))
        var linked = Set<String>()
        for other in notes(in: tree, where: { $0.isLocked && !own.contains(VaultPath.normalized($0.id)) }) {
            guard let text = lockedText(vault, other.id, session: session) else { return nil }
            linked.formUnion(attachments(in: text, of: other.id, index: index, tree: tree))
        }
        return linked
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

    /// An encrypted copy of `path` named `copyName` (a plain name, in the folder of `path`); the original stays.
    /// Returns the path of the protected copy.
    static func encryptCopy(
        vault: Vault, path: String, copyName: String, key: LockPublicKey, session: LockSession?
    ) -> Result<String, AttachmentIssue.Reason> {
        guard let source = regularFile(vault, path) else { return .failure(.unreadable) }
        guard let bytes = size(of: path, in: vault), bytes <= sizeLimit else {
            return .failure(.tooLarge)
        }
        guard let plain = try? Data(contentsOf: source) else { return .failure(.unreadable) }
        let copyPath = LockedAttachment.protectedName(for: VaultPath.join(VaultPath.parent(of: path), copyName))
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
    static func decryptInPlace(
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

    // MARK: Redirecting links

    /// Writes the links of the plain note `note` that point to the attachments in `renames` (path to new plain name,
    /// same folder) with the new name. Only the file name inside the link changes; a `#page=3` and everything else stay.
    /// Returns `false` when the note could not be read or written, or when it changed after it was read (it is left
    /// as it was: a concurrent edit is never overwritten). `beforeWrite` runs between reading and writing (tests).
    static func redirectLinks(
        vault: Vault, tree: TreeItem, note: String, renames: [String: String], beforeWrite: (() -> Void)? = nil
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
            try vault.replaceNote((hadBOM ? "\u{FEFF}" : "") + result, at: note, ifUnchangedFrom: text)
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
        var edits: [(range: NSRange, replacement: String)] = []
        let source = text as NSString
        for link in fileLinks(in: text) {
            guard
                let target = index.resolveAttachment(linkTarget: link.target, isWikilink: link.isWikilink, from: note),
                let newName = renames[target.path], let range = link.targetRange
            else { continue }
            let nsRange = NSRange(location: range.lowerBound, length: range.count)
            guard nsRange.location >= 0, NSMaxRange(nsRange) <= source.length else { return .invalid }
            let written = source.substring(with: nsRange)
            if link.isVaultURL {
                guard let url = redirectedVaultURL(written, to: newName, from: target.path) else { return .invalid }
                edits.append((nsRange, url))
                continue
            }
            edits.append(
                (
                    nsRange,
                    replacingFileName(
                        in: written, with: newName, percentEncoded: link.percentEncoded, decoded: link.target)
                ))
        }
        guard !edits.isEmpty else { return .unchanged }
        let result = NSMutableString(string: text)
        for edit in edits.sorted(by: { $0.range.location > $1.range.location }) {
            result.replaceCharacters(in: edit.range, with: edit.replacement)
        }
        return .rewritten(result as String)
    }

    /// `note62://vault/attachments/photo.jpg?x#page=2` (written) with `photo-2.jpg` for the file stored at `stored` gives
    /// `note62://vault/attachments/photo-2.jpg?x#page=2`: the folder of the file the URL names, the new name, and the
    /// query and the fragment as written. `nil` when the text is not a URL of the vault (it was read through
    /// escapes this rewrite does not repeat): the caller keeps the link and reports it.
    static func redirectedVaultURL(_ written: String, to name: String, from stored: String) -> String? {
        // Read as the parser reads it: `&#38;` is not the `#` of a fragment. The query and the fragment are written
        // back with `&` as `&amp;`, which HTML and a Markdown destination both read as `&`.
        guard let parts = VaultURL.parts(of: VaultURL.decodingHTMLReferences(written)) else { return nil }
        let suffix = parts.suffix.replacingOccurrences(of: "&", with: "&amp;")
        let folder = VaultPath.parent(of: LockedAttachment.plainPath(of: stored) ?? stored)
        let segments = (folder.isEmpty ? [] : folder.split(separator: "/").map(String.init)) + [name]
        return parts.prefix + "/" + segments.map { AttachmentLink.encodedSegment($0) }.joined(separator: "/")
            + suffix
    }

    /// `attachments/photo.jpg#page=2` with `photo-2.jpg` gives `attachments/photo-2.jpg#page=2`.
    /// `decoded` is the destination as the model reads it (backslashes, character references and percent encoding
    /// resolved). When the written text does not split into the same segments (`attachments%2Fpic.png`), the new
    /// destination is built from the decoded segments and written out again, so that the model and the renderer
    /// read the folder of the file back.
    static func replacingFileName(
        in written: String, with name: String, percentEncoded: Bool, decoded: String? = nil
    ) -> String {
        // The `#` of a numeric character reference (`&#38;`) is not the start of the fragment.
        var fragmentStart = written.endIndex
        var previous: Character?
        for index in written.indices {
            if written[index] == "#", previous != "&" {
                fragmentStart = index
                break
            }
            previous = written[index]
        }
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
}
