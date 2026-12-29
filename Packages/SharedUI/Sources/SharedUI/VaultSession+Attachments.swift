import EditorKit
import Foundation
import IndexKit
import LockKit
import VaultKit

/// Something that becomes an attachment of a note.
public enum AttachmentSource: Sendable, Equatable {
    /// A file (from the pasteboard or a drop); the original stays where it is.
    case file(URL)
    /// An image without a file (a screenshot on the pasteboard).
    case image(Data, fileExtension: String)
    /// Bytes that came from the network ("Download to Vault", #967): named after the address they came from.
    case named(Data, base: String, fileExtension: String)
    /// A drawing made in the app (docs/05): a PNG with its strokes, stored as `<base>-….sketch.png`.
    case drawing(Data, base: String)
}

/// An attachment that could not be stored. The app shows its own localized text around `name` and `message`.
public struct AttachmentFailure: Equatable, Sendable {
    /// The file name, or `nil` when it is not known (a pasted image).
    public let name: String?
    /// The system description of the problem.
    public let message: String
    /// The photo was refused because its location cannot be removed (docs/05).
    var isPhotoLocation = false
}

extension VaultSession {
    // MARK: - Into a note

    /// Stores `sources` as attachments of the note `note` (docs/05): into `attachments/` next to the note, named
    /// `<name>-YYYY-MM-DD-HHMM.<extension>` and unique in the whole vault. Returns the vault paths of what was
    /// stored; a source that fails is reported in ``attachmentFailure`` and the others still go on.
    ///
    /// For a protected note (docs/16) the attachment is encrypted before it is written (`name.jpg.n62lock`, needs only
    /// the public key); the returned path is the plain one, which is what the link in the note says. Without
    /// readable keys, or over ``LockedAttachment/maximumPlainSize``, nothing is stored (never as a readable file).
    @discardableResult
    public func storeAttachments(_ sources: [AttachmentSource], forNote note: String) -> [String] {
        let folder = VaultPath.join(VaultPath.parent(of: note), AttachmentNaming.folderName)
        let noteName = LockedNoteName.stem(VaultPath.name(of: note))
        var key: LockPublicKey?
        // Also a readable note that reached a protected folder from outside, and one at the top of the vault whose folder
        // of attachments is protected: nothing readable is written there.
        let isProtected = isProtectedNote(note) || isInLockedFolder(folder)
        guard isProtected || !isProtectionUnclear(of: folder) else {
            attachmentFailure = AttachmentFailure(name: nil, message: Self.unclearProtectionMessage)
            return []
        }
        if isProtected {
            locks.refresh()
            guard let publicKey = try? locks.publicKey() else {
                attachmentFailure = AttachmentFailure(
                    name: nil, message: String(localized: "The keys of the protected notes cannot be read."))
                return []
            }
            key = publicKey
        }
        var taken = root.fileNames
        var stored: [String] = []
        for source in sources {
            let data: Data
            let base: String
            let fileExtension: String
            switch source {
            case .file(let url):
                // A protected attachment has a lower limit, checked before the file is read into memory.
                let limit = key == nil ? Self.maxAttachmentSize : LockedAttachment.maximumPlainSize
                guard let contents = read(url, limit: limit) else { continue }
                data = contents
                base = url.deletingPathExtension().lastPathComponent
                fileExtension = AttachmentNaming.cleanExtension(url.pathExtension)
            case .image(let bytes, let imageExtension):
                data = bytes
                base = noteName
                fileExtension = AttachmentNaming.cleanExtension(imageExtension)
            case .named(let bytes, let name, let namedExtension):
                data = bytes
                base = name
                fileExtension = AttachmentNaming.cleanExtension(namedExtension)
            case .drawing(let bytes, let name):
                data = bytes
                base = name
                fileExtension = DrawingFile.fileExtension  // two parts: not to be cleaned
            }
            let date = now()
            let path = create(data, inFolder: folder, failureName: base, taken: &taken, encryptWith: key) { isTaken in
                AttachmentNaming.uniqueName(base: base, fileExtension: fileExtension, date: date, isTaken: isTaken)
            }
            if let path { stored.append(path.plain) }
        }
        return stored
    }

    /// The text to insert in the note `note` for `sources`: one link per stored attachment, one per line. `nil`
    /// when nothing could be stored.
    public func attachmentLinks(for sources: [AttachmentSource], inNote note: String) -> String? {
        let paths = storeAttachments(sources, forNote: note)
        guard !paths.isEmpty else { return nil }
        return paths.map { AttachmentLink.text(for: $0, from: note, style: attachmentLinkStyle) }
            .joined(separator: "\n")
    }

    /// The text for the files picked by the command "Attachment…" (docs/03): they are stored the way pasted and
    /// dropped ones are, and one link per file, one per line, is returned (see ``AttachmentLink``). `nil` when
    /// nothing could be stored.
    public func attachmentLinks(
        forPicked urls: [URL], inNote note: String, mode: AttachmentInsertMode
    ) -> String? {
        let paths = storeAttachments(urls.map { .file($0) }, forNote: note)
        guard !paths.isEmpty else { return nil }
        return paths.map { AttachmentLink.text(for: $0, from: note, style: attachmentLinkStyle, mode: mode) }
            .joined(separator: "\n")
    }

    /// Whether the command "Attachment…" can insert now: the editor of a Markdown note is what the window shows (no
    /// attachment, view, task view or outside file covers it).
    public var canInsertAttachment: Bool {
        guard let note = openNote, !note.isPlainText else { return false }
        return openAttachmentPath == nil && openView == nil && taskView == nil && externalFile == nil
    }

    /// Makes the editor of the open note take pasted and dropped files and images.
    func connectAttachments(of note: OpenNote) {
        let path = note.path
        note.editor.attachmentPicker = { [weak self] in self?.attachmentPicker?(path) }
        note.editor.hasAttachmentPicker = { [weak self] in self?.attachmentPicker != nil }
        note.editor.attachmentProvider = { [weak self] attachment in
            guard let self else { return nil }
            switch attachment {
            case .files(let urls): return attachmentLinks(for: urls.map { .file($0) }, inNote: path)
            case .image(let data, let fileExtension):
                return attachmentLinks(for: [.image(data, fileExtension: fileExtension)], inNote: path)
            }
        }
    }

    /// Closes the attachment that is shown and shows the open note again.
    public func closeAttachment() {
        openAttachmentPath = nil
    }

    // MARK: - Into the tree

    /// Copies files dropped on the folder `folder` (`""` is the vault root) into it under their own names; a name
    /// that exists gets `-2`, `-3`, ... before the extension. Returns the vault paths of the copies (plain names for protected ones); the selection is the stored file.
    @discardableResult
    public func importFiles(_ urls: [URL], intoFolder folder: String) -> [String] {
        guard folder.isEmpty || root.item(at: folder)?.isFolder == true, mayWriteFiles(into: folder) else { return [] }
        var taken = Set<String>()
        for child in root.item(at: folder)?.children ?? [] {
            taken.insert(VaultPath.folded(child.name))
            // A protected attachment is known by the name of the plain file too.
            if let plain = LockedAttachment.plainName(of: child.name) { taken.insert(VaultPath.folded(plain)) }
        }
        var stored: [String] = []
        var onDisk: [String] = []  // what is in the tree (a protected attachment as `name.ext.n62lock`)
        for url in urls where url.isFileURL {
            guard var data = read(url) else { continue }
            let name = url.lastPathComponent
            // The name of the copy follows the rules of attachments: no hidden file (a leading dot), no characters
            // that break links.
            let stem = AttachmentNaming.sanitized((name as NSString).deletingPathExtension)
            var fileExtension = AttachmentNaming.sanitized((name as NSString).pathExtension, fallback: "")
            // A note copied in is a new note: it gets a new stable ID (docs/02, "New notes"). One that is not UTF-8
            // text is copied as it is.
            if fileExtension.lowercased() == "md", let text = String(data: data, encoding: .utf8) {
                data = Data(StableNoteID.newNote(text).utf8)
            }
            // Everything dropped into a protected folder is encrypted before it is written: a note as `.md.n62lock`,
            // any other file (an attachment) as `name.ext.n62lock`. Without the keys it is refused (never stored
            // readable).
            var key: LockPublicKey?
            if isInLockedFolder(folder) {
                guard let publicKey = try? locks.publicKey() else {
                    attachmentFailure = AttachmentFailure(
                        name: name, message: String(localized: "The keys of the protected notes cannot be read."))
                    continue
                }
                if fileExtension.lowercased() == LockedFile.pathExtension {
                    // Protected already (a backup of the vault): stored as it is, never encrypted twice. What only
                    // has the name and is no container is refused, as it would be stored readable.
                    guard (try? LockedFile.keyID(of: data)) != nil else {
                        attachmentFailure = AttachmentFailure(
                            name: name, message: String(localized: "The file is not a valid protected file."))
                        continue
                    }
                } else if fileExtension.lowercased() == "md" {
                    guard let encrypted = try? LockedFile.encrypt(data, to: publicKey) else {
                        attachmentFailure = AttachmentFailure(
                            name: name, message: String(localized: "The file could not be encrypted."))
                        continue
                    }
                    data = encrypted
                    fileExtension = "md." + LockedFile.pathExtension
                } else {
                    key = publicKey
                }
            }
            let path = create(data, inFolder: folder, failureName: name, taken: &taken, encryptWith: key) { isTaken in
                AttachmentNaming.firstFree(stem: stem, fileExtension: fileExtension, isTaken: isTaken)
            }
            if let path {
                stored.append(path.plain)
                onDisk.append(path.stored)
            }
        }
        // The selection is a path of the tree: the file as it is stored, not the plain name a link would use.
        if let first = onDisk.first {
            if !folder.isEmpty { expanded.insert(folder) }
            expandAncestors(of: first)
            selection = first
        }
        return stored
    }

    /// Stores a drawing that may not replace its file `path` under the next free name beside it.
    func storeDrawingCopy(_ data: Data, of path: String, encryptWith key: LockPublicKey? = nil) -> String? {
        let folder = VaultPath.parent(of: path)
        guard key != nil || mayWriteFiles(into: folder) else { return nil }
        var stem = VaultPath.name(of: path)
        let suffix = "." + DrawingFile.fileExtension
        stem =
            stem.lowercased().hasSuffix(suffix)
            ? String(stem.dropLast(suffix.count)) : (stem as NSString).deletingPathExtension
        var taken = root.fileNames
        return create(data, inFolder: folder, failureName: stem, taken: &taken, encryptWith: key) { isTaken in
            AttachmentNaming.firstFree(stem: stem, fileExtension: DrawingFile.fileExtension, isTaken: isTaken)
        }?.plain
    }

    /// Stores a file that is encrypted already, under the attachments of `original` (a note, or a folder ending
    /// with `/`). Returns the plain path its link names; no key is needed.
    func storeSealed(_ data: Data, extension fileExtension: String, name: String, beside original: String) -> String? {
        let parent = original.hasSuffix("/") ? String(original.dropLast()) : VaultPath.parent(of: original)
        let folder = VaultPath.join(parent, AttachmentNaming.folderName)
        let sealed = fileExtension + "." + LockedFile.pathExtension
        var taken = root.fileNames
        let date = now()
        let stored = create(data, inFolder: folder, failureName: name, taken: &taken) { isTaken in
            AttachmentNaming.uniqueName(base: name, fileExtension: sealed, date: date) { candidate in
                // Neither the file nor a readable one of the name the link uses.
                isTaken(candidate) || existsOnDisk(VaultPath.join(folder, String(candidate.dropLast(8))))
            }
        }
        return stored.flatMap { LockedAttachment.plainPath(of: $0.stored) }
    }

    // MARK: - Helpers

    /// The biggest file that is stored as an attachment (bytes).
    nonisolated static let maxAttachmentSize = ShareClip.maximumFileSize

    /// The refusal of a file over `maxAttachmentSize`; the limit is written by the formatter in the language of the
    /// user (it is 256 MiB, which the binary style shows as "256 MB"), never typed into the text.
    nonisolated static func tooLargeMessage(limit: Int = maxAttachmentSize) -> String {
        let size = Int64(limit).formatted(.byteCount(style: .binary))
        return String(localized: "The file is larger than \(size).")
    }

    /// The contents of a file the user handed over; a folder or an unreadable file is a failure.
    private func read(_ url: URL, limit: Int = maxAttachmentSize) -> Data? {
        let didStart = url.startAccessingSecurityScopedResource()
        defer { if didStart { url.stopAccessingSecurityScopedResource() } }
        do {
            let values = try url.resourceValues(forKeys: [.isDirectoryKey])
            if values.isDirectory == true {
                throw CocoaError(.fileReadInvalidFileName, userInfo: [NSLocalizedDescriptionKey: "A folder."])
            }
            // The file is read here, on the calling thread (the editor asks for the link of a paste at once): a file
            // that is too big is refused instead of freezing the window.
            if let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > limit {
                throw CocoaError(
                    .fileReadTooLarge,
                    userInfo: [NSLocalizedDescriptionKey: Self.tooLargeMessage(limit: limit)])
            }
            return try Data(contentsOf: url, options: .mappedIfSafe)
        } catch {
            attachmentFailure = AttachmentFailure(
                name: url.lastPathComponent, message: (error as NSError).localizedDescription)
            return nil
        }
    }

    /// Writes `data` under the first free name. Every file that is put into the vault from outside comes here (pasted,
    /// dropped, picked, taken, shared, downloaded, for a readable or a protected note), so this is where a photo loses
    /// its location (``withoutPhotoLocation(_:name:)``), before it is encrypted. A name that was free in the tree but was taken on disk meanwhile
    /// (a file the watcher has not reported yet, another writer) is skipped; for a protected attachment also one whose
    /// readable name is taken on disk.
    ///
    /// With `key` the attachment is encrypted and stored as `<name>.n62lock` (docs/16); the result has the plain path (what a
    /// link says) and the stored one (what is in the tree). A file over ``LockedAttachment/maximumPlainSize`` is refused then.
    func create(
        _ data: Data, inFolder folder: String, failureName: String, taken: inout Set<String>,
        encryptWith key: LockPublicKey? = nil, makeName: ((String) -> Bool) -> String
    ) -> (plain: String, stored: String)? {
        guard let data = withoutPhotoLocation(data, name: failureName) else { return nil }
        var content = data
        if let key {
            guard data.count <= LockedAttachment.maximumPlainSize else {
                attachmentFailure = AttachmentFailure(
                    name: failureName,
                    message: String(localized: "A protected attachment can be at most 50 MB."))
                return nil
            }
            guard let encrypted = try? LockedFile.encrypt(data, to: key) else {
                attachmentFailure = AttachmentFailure(
                    name: failureName, message: String(localized: "The file could not be encrypted."))
                return nil
            }
            content = encrypted
        }
        var extra = Set<String>()
        for _ in 0..<100 {
            let known = taken
            let fileName = makeName { known.contains($0) || extra.contains($0) }
            let path = VaultPath.join(folder, fileName)
            let stored = key == nil ? path : LockedAttachment.protectedName(for: path)
            // The preview serves a readable file before its encrypted twin: a protected attachment must not get the
            // name of a readable one that appeared on disk meanwhile.
            if key != nil, existsOnDisk(path) {
                extra.insert(VaultPath.folded(fileName))
                continue
            }
            do {
                try vault.createFile(content, at: stored)
                taken.insert(VaultPath.folded(fileName))
                addToTree(stored)
                return (path, stored)
            } catch VaultError.alreadyExists {
                extra.insert(VaultPath.folded(fileName))
            } catch {
                attachmentFailure = AttachmentFailure(
                    name: failureName, message: (error as NSError).localizedDescription)
                return nil
            }
        }
        attachmentFailure = AttachmentFailure(name: failureName, message: String(localized: "No free name was found."))
        return nil
    }

    /// Whether anything (a file, a folder, a broken link) is at `path` on disk.
    func existsOnDisk(_ path: String) -> Bool {
        guard let url = try? vault.url(for: path) else { return false }
        return (try? FileManager.default.attributesOfItem(atPath: url.path)) != nil
    }

    /// Shows a file that was just written in the tree without waiting for the watcher.
    func addToTree(_ path: String) {
        let item = TreeItem(
            id: path, name: VaultPath.name(of: path),
            kind: (path as NSString).pathExtension.lowercased() == "md"
                || LockedNoteName.isLocked(VaultPath.name(of: path))
                ? .note : .attachment)
        // The folders that do not exist yet in the tree (`attachments` of a note) come with the file.
        var current = VaultPath.parent(of: path)
        var wrapped = item
        while !current.isEmpty, root.item(at: current) == nil {
            wrapped = TreeItem(
                id: current, name: VaultPath.name(of: current), kind: .folder, children: [wrapped])
            current = VaultPath.parent(of: current)
        }
        if let updated = root.replacing(path: wrapped.id, with: wrapped) { setRoot(updated) }
    }
}

extension VaultSession {
    /// Opens `path` in the editor when the editor takes it, for a link or a list that hands over every attachment;
    /// says whether it did. What it does not take is for the viewer of the platform.
    public func openInEditor(_ path: String) -> Bool {
        guard root.item(at: path)?.opensInEditor == true, !opensInViewer(path) else { return false }
        open(path)
        return true
    }

    /// Whether a file that could not be read into the editor can still be looked at in the viewer of the platform:
    /// a source file that is too large or not UTF-8 text.
    public func offersViewer(for failure: NoteFailure, at path: String) -> Bool {
        guard abilities.previewsFiles, root.item(at: path)?.isAttachment == true else { return false }
        return failure == .tooLarge || failure == .notUTF8
    }
}
