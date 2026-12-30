import Foundation
import OSLog
import VaultKit

/// Where a shared link or text is written as a note: a vault session does it (``VaultSession/captureWebClip(_:id:)``), tests
/// use a fake.
@MainActor
public protocol WebClipWriter: AnyObject {
    /// Writes the note of `clip` (`id`: the identity of its record) with `attachments` (its files); returns its
    /// vault path. When a note of this `id` is there already (an earlier run was interrupted after writing it),
    /// nothing is written and that note's path is returned. `pictures` downloads those of an article.
    func captureWebClip(
        _ clip: ShareClip, attachments: [AttachmentSource], id: String, pictures: ArticlePictures
    ) async throws -> String
}

extension VaultSession: WebClipWriter {}

/// Takes the links the Share extension left in the mailbox and makes notes of them (docs/10, "Sdílení do
/// Note62"). Nothing is lost: a record is deleted only after its note was written, a record that cannot be read is
/// put aside with the reason (and logged), and a record whose note could not be written stays for the next run.
@MainActor
public final class ShareClipIntake {
    /// What one run did.
    public struct Result: Equatable, Sendable {
        /// Paths of the notes made.
        public var written: [String] = []
        /// Records put aside because they cannot be read or are no link.
        public var rejected = 0
        /// Records left in the mailbox (no vault to write to, or the write failed).
        public var kept = 0
    }

    private static let log = Logger(subsystem: "app.note62", category: "share-clips")

    private let mailbox: ShareClipMailbox
    /// After this time the records that wait for the marks of the protected folders are tried again.
    private let retryDelay: Duration
    private var retry: Task<Void, Never>?
    /// Deletes a handled record (a seam for tests; the mailbox does it).
    private let remove: (ShareClipMailbox.Entry) throws -> Void
    private let writer: @MainActor () async -> (any WebClipWriter)?
    /// A picture without a file of its own as an attachment (the app converts what docs/05 says, HEIC to JPEG).
    private let photo: @MainActor (URL) async -> AttachmentSource?
    private let pictures: @MainActor () -> ArticlePictures
    private var watch: ShareClipMailbox.Watch?
    private var running = false
    private var again = false

    /// `writer` gives the vault to write to (`nil`: none is open and none can be opened, the records wait).
    public init(
        mailbox: ShareClipMailbox, retryDelay: Duration = .seconds(20),
        writer: @escaping @MainActor () async -> (any WebClipWriter)?,
        remove: ((ShareClipMailbox.Entry) throws -> Void)? = nil,
        photo: @escaping @MainActor (URL) async -> AttachmentSource? = { .file($0) },
        pictures: @escaping @MainActor () -> ArticlePictures = { ArticlePictures() }
    ) {
        self.mailbox = mailbox
        self.retryDelay = retryDelay
        self.photo = photo
        self.pictures = pictures
        self.remove = remove ?? { try mailbox.remove($0) }
        self.writer = writer
    }

    /// Takes what is in the mailbox now and everything that comes later (a watch of the folder).
    public func start() {
        guard watch == nil else { return }
        watch = mailbox.watch { [weak self] in
            Task { @MainActor in await self?.drain() }
        }
        Task { await drain() }
    }

    public func stop() {
        watch?.cancel()
        watch = nil
        retry?.cancel()
        retry = nil
    }

    /// Handles the records in the mailbox, oldest first. A call during a run makes the run go over the mailbox once
    /// more instead of overlapping with it.
    @discardableResult
    public func drain() async -> Result {
        var total = Result()
        guard !running else {
            again = true
            return total
        }
        running = true
        defer { running = false }
        repeat {
            again = false
            let round = await handlePending()
            total.written += round.written
            total.rejected += round.rejected
            total.kept = round.kept
        } while again
        return total
    }

    private func handlePending() async -> Result {
        var result = Result()
        mailbox.removeLeftovers()
        var vault: (any WebClipWriter)?
        var vaultAsked = false
        for entry in mailbox.pending() {
            let clip: ShareClip
            do {
                clip = try mailbox.read(entry)
            } catch is DecodingError {
                reject(entry, reason: "Not a valid record.", into: &result)
                continue
            } catch {
                // The file cannot be read now (the device is locked): it waits, nothing is wrong with it.
                result.kept += 1
                continue
            }
            guard clip.content != nil else {
                reject(entry, reason: "Neither a file, nor an http or https link, nor a text.", into: &result)
                continue
            }
            // The files of a record are taken with it or not at all.
            let files = (clip.files ?? []).map { ($0, mailbox.url(of: $0, in: entry)) }
            guard mailbox.doneNote(for: entry) != nil || files.allSatisfy({ $0.1 != nil }) else {
                reject(entry, reason: "A file of the record is missing.", into: &result)
                continue
            }
            if !vaultAsked {
                vault = await writer()
                vaultAsked = true
            }
            guard let vault else {
                result.kept += 1
                continue
            }
            do {
                // The note of this record may be there already (its deletion failed or the app ended before it):
                // then only the record goes, or the note would be made twice.
                if mailbox.doneNote(for: entry) == nil {
                    var attachments: [AttachmentSource] = []
                    for case (let file, let url?) in files {
                        // A picture that cannot be converted is kept as it is.
                        let converted = file.photo ? await photo(url) : nil
                        attachments.append(converted ?? .file(url))
                    }
                    let path = try await vault.captureWebClip(
                        clip, attachments: attachments, id: entry.id, pictures: pictures())
                    try? mailbox.markDone(entry, note: path)
                    result.written.append(path)
                }
                do {
                    try remove(entry)
                } catch {
                    let reason = error.localizedDescription
                    Self.log.error("Shared item \(entry.name, privacy: .public) was not deleted: \(reason)")
                    result.kept += 1
                }
            } catch {
                let reason = error.localizedDescription
                Self.log.error("Shared item \(entry.name, privacy: .public) was not written: \(reason)")
                result.kept += 1
            }
        }
        if result.kept > 0, (vault as? VaultSession)?.isProtectionUnclear == true { retryLater() }
        return result
    }

    /// Nothing in the mailbox changes when the marks of the protected folders are here again.
    private func retryLater() {
        retry?.cancel()
        retry = Task { [weak self, retryDelay] in
            try? await Task.sleep(for: retryDelay)
            guard !Task.isCancelled, let self else { return }
            retry = nil
            await drain()
        }
    }

    private func reject(_ entry: ShareClipMailbox.Entry, reason: String, into result: inout Result) {
        Self.log.error("Shared item \(entry.name, privacy: .public) was set aside: \(reason, privacy: .public)")
        do {
            try mailbox.reject(entry, reason: reason)
            result.rejected += 1
        } catch {
            // Not moved: it stays where it is, to be tried again.
            result.kept += 1
        }
    }
}

extension VaultSession {
    /// The folder the notes of shared links go to: `WebClips` in the folder with the role Resources (`Resources/`
    /// without the role).
    public var webClipFolder: String {
        WebClipNote.folder(resources: vault.folder(for: .resources))
    }

    /// The first scan is done: before it the tree is empty, and a folder of the vault would look deleted.
    private var knowsItsFolders: Bool { !isLoading && scanFailure == nil }

    /// The folder the note of `clip` goes to. A chosen folder is used only while it is a folder of this vault;
    /// otherwise (another vault, renamed, deleted) the note goes where its content goes by default.
    func shareFolder(for clip: ShareClip) -> String {
        let fallback: ShareClipPlace
        if case .link = clip.content { fallback = .webClips } else { fallback = .inbox }
        switch clip.place ?? fallback {
        case .inbox: return captureFolder
        case .webClips: return webClipFolder
        case .folder(let path):
            if clip.vault == vault.id, allFolders.contains(path) { return path }
            return fallback == .inbox ? captureFolder : webClipFolder
        }
    }

    /// Writes the note of a shared link or text into ``shareFolder(for:)`` (made when it is missing) by the same path
    /// as every other write of the app: the name is never taken from an existing note (a number is added), and a
    /// protected folder gets an encrypted note or nothing, never plain text. The note is not opened.
    /// - Returns: the vault path of the note.
    @discardableResult
    public func captureWebClip(
        _ clip: ShareClip, attachments: [AttachmentSource] = [], id: String,
        pictures: ArticlePictures = ArticlePictures()
    ) async throws -> String {
        guard let content = clip.content else { throw QuickCaptureError.empty }
        var folder = try knownShareFolder(for: clip)
        // An earlier run may have written the note and been interrupted before the record was marked or deleted.
        if let existing = await existingWebClip(id: id, in: folder, since: clip.captured) { return existing }
        var downloaded: [String: RemoteImageResponse] = [:]
        if case .link = content, let article = clip.article, !isInLockedFolder(folder) {
            downloaded = try await pictures.download(of: article)
            // The vault may have changed on the way: the folder can be protected, renamed or gone by now.
            folder = try knownShareFolder(for: clip)
        }
        // The attachments of a protected folder would lie next to its encrypted notes in plain form (docs/05).
        if let first = clip.files?.first {
            do { try requirePlainFolder(folder) } catch {
                if case .locked? = error as? QuickCaptureError {
                    sayThatShareWaits(id, file: (first.path as NSString).lastPathComponent, folder: folder)
                }
                throw error
            }
        }
        guard attachments.count == clip.files?.count ?? 0 else { throw QuickCaptureError.failed(message: "") }
        let name: String
        let text: String
        /// Stores the files for the note called `name`; the links to them.
        func stored(for name: String) throws -> [String] {
            try storeShared(
                attachments, forNote: VaultPath.join(folder, VaultSession.fileName(forTitle: name) + ".md"),
                since: clip.captured, id: id)
        }
        switch content {
        case .link(let url):
            name = WebClipNote.fileName(title: clip.title, url: url)
            let files = try stored(for: name)
            var clip = clip
            clip.article = clip.article.map {
                storeArticlePictures(
                    downloaded, of: $0, since: clip.captured,
                    note: VaultPath.join(folder, VaultSession.fileName(forTitle: name) + ".md"))
            }
            text = WebClipNote.text(for: clip, url: url, id: id, files: files)
        case .text(let shared):
            name = WebClipNote.fileName(title: clip.title, text: shared)
            text = WebClipNote.note(for: clip, text: shared, id: id)
        case .files(let files):
            let first = (files[0].path as NSString).lastPathComponent
            name = WebClipNote.fileName(
                title: clip.title, text: files[0].photo ? "Shared photo" : (first as NSString).deletingPathExtension)
            let links = try stored(for: name)
            // The address or the text that came with the files is kept under them.
            let extra = [links.joined(separator: "\n"), clip.url, clip.text ?? ""].filter { !$0.isEmpty }
            text = WebClipNote.note(for: clip, text: extra.joined(separator: "\n\n"), id: id)
        }
        return try await writeCapturedNote(title: name, text: text, folder: folder)
    }

    /// ``shareFolder(for:)`` by the roles and marks on the disk now. Throws while the folders of the vault, or which
    /// of them are protected, are not known: the record waits for the next run.
    private func knownShareFolder(for clip: ShareClip) throws -> String {
        guard knowsItsFolders, !isStopped else { throw QuickCaptureError.failed(message: "") }
        vault.refreshFolderRoles(replayingMoves: false)
        applyFolderRoles(to: loadedSettings)
        refreshLockedFolders()
        let folder = shareFolder(for: clip)
        guard !isProtectionUnclear(of: folder) else {
            // It is tried at every run and said once.
            if !protection.saidThatSharesWait { writeRefusal = Self.sharesWaitMessage }
            protection.saidThatSharesWait = true
            throw QuickCaptureError.failed(message: Self.unclearProtectionMessage)
        }
        protection.saidThatSharesWait = false
        return folder
    }

    /// The record waits and is tried at every run; what it waits for is said once.
    private func sayThatShareWaits(_ id: String, file: String, folder: String) {
        guard protection.sharesSaidToWait.insert(id).inserted else { return }
        let message = String(
            localized:
                "“\(file)” waits: the folder “\(folder)” is protected and takes no files. Remove the protection or choose another folder."
        )
        writeRefusal = [writeRefusal, message].compactMap { $0 }.joined(separator: "\n\n")
    }

    private static var sharesWaitMessage: String {
        String(
            localized:
                "It is not known yet which folders are protected. What you shared waits and is stored once it is known."
        )
    }

    /// The links to `sources`, stored as attachments of `note`. A file that an interrupted run has stored already
    /// is taken as it is, so no run makes a second copy.
    private func storeShared(
        _ sources: [AttachmentSource], forNote note: String, since: Date, id: String
    ) throws -> [String] {
        var used = Set<String>()
        return try sources.map { source in
            var stored = earlierCopy(source, note: note, since: since, except: used)
            if stored == nil {
                attachmentFailure = nil
                stored = storeAttachments([source], forNote: note).first
            }
            guard let stored else {
                // The record waits; the alert of the note must not repeat the failure at every run.
                let message = attachmentFailure?.message ?? ""
                if !isNewRefusal(attachmentFailure, ofShare: id) { attachmentFailure = nil }
                throw QuickCaptureError.failed(message: message)
            }
            used.insert(stored)
            return AttachmentLink.text(for: stored, from: note, style: attachmentLinkStyle)
        }
    }

    /// An attachment beside `note` with the name ``storeAttachments(_:forNote:)`` would give `source` (whatever its
    /// time and number), written since it was shared and holding the same bytes (a photo may have lost its location).
    /// Files are compared on disk; only a picture that differs is loaded.
    func earlierCopy(_ source: AttachmentSource, note: String, since: Date, except: Set<String>) -> String? {
        let base: String
        let fileExtension: String
        switch source {
        case .file(let url):
            base = url.deletingPathExtension().lastPathComponent
            fileExtension = AttachmentNaming.cleanExtension(url.pathExtension)
        case .image(_, let imageExtension):
            base = LockedNoteName.stem(VaultPath.name(of: note))
            fileExtension = AttachmentNaming.cleanExtension(imageExtension)
        case .named(_, let name, let namedExtension):
            base = name
            fileExtension = AttachmentNaming.cleanExtension(namedExtension)
        case .drawing:
            return nil
        }
        let folder = VaultPath.join(VaultPath.parent(of: note), AttachmentNaming.folderName)
        guard let directory = try? vault.url(for: folder) else { return nil }
        let prefix = VaultPath.folded(AttachmentNaming.sanitized(base) + "-")
        let suffix = fileExtension.isEmpty ? "" : "." + fileExtension
        let found =
            (try? FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for url in found {
            let name = url.lastPathComponent
            let path = VaultPath.join(folder, name)
            guard !except.contains(path), VaultPath.folded(name).hasPrefix(prefix), name.hasSuffix(suffix),
                let changed = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                changed >= since.addingTimeInterval(-5)
            else { continue }
            switch source {
            case .file(let original):
                if FileManager.default.contentsEqual(atPath: original.path, andPath: url.path) { return path }
                guard AttachmentKind(fileName: name) == .image,
                    let data = try? Data(contentsOf: original, options: .mappedIfSafe),
                    let copy = try? Data(contentsOf: url, options: .mappedIfSafe)
                else { continue }
                if PhotoLocation.isStoredCopy(copy, of: data) { return path }
            case .image(let data, _), .named(let data, _, _):
                guard let copy = try? Data(contentsOf: url, options: .mappedIfSafe) else { continue }
                if PhotoLocation.isStoredCopy(copy, of: data) { return path }
            case .drawing:
                break
            }
        }
        return nil
    }

    /// Leaves the folders the window of the Share extension offers in `container` (see ``SharePlaces``).
    public func writeSharePlaces(to container: URL) {
        guard knowsItsFolders else { return }
        let places = SharePlaces.list(
            vault: vault.id, folders: allFolders, locked: markedFolders, isUnclear: isProtectionUnclear,
            inbox: captureFolder, webClips: webClipFolder)
        guard places != SharePlaces.load(from: container) else { return }
        try? places.save(to: container)
    }

    /// The note in `folder` whose frontmatter has `share_id: id`. Only notes changed since the link was shared are
    /// read (the note of the record cannot be older), so a big folder costs nothing. A locked note cannot be read.
    private func existingWebClip(id: String, in folder: String, since date: Date) async -> String? {
        let root = vault.rootURL
        let needle = Data(("\n" + WebClipNote.shareIDLine(id) + "\n").utf8)
        let found = await OffMain.job { () -> String? in
            let directory = root.appending(path: folder, directoryHint: .isDirectory)
            let keys: [URLResourceKey] = [.contentModificationDateKey]
            let files =
                (try? FileManager.default.contentsOfDirectory(
                    at: directory, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])) ?? []
            for url in files where url.pathExtension == "md" {
                let changed = (try? url.resourceValues(forKeys: Set(keys)))?.contentModificationDate
                guard let changed, changed >= date.addingTimeInterval(-5) else { continue }
                guard let handle = try? FileHandle(forReadingFrom: url) else { continue }
                defer { try? handle.close() }
                let head = (try? handle.read(upToCount: 2048)) ?? Data()
                if head.range(of: needle) != nil {
                    return VaultPath.join(folder, url.lastPathComponent)
                }
            }
            return nil
        }.value
        return found
    }
}
