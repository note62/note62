import CryptoKit
import Foundation
import LockKit
import VaultKit

/// A drawing that is not finished, kept while the app is in the background, where the system may end it (docs/05).
/// It lies in the Application Support of the app, never in the vault. A draft that is found again becomes a new note
/// of the Inbox, like a voice note that was left. The draft of a protected note is only ever written encrypted
/// (``keepEncrypted(_:id:beside:to:)``).
public struct DrawingDrafts: Sendable {
    /// Posted when a canvas that went away unfinished left a draft: a window that shows the vault recovers it.
    public static let leftBehind = Notification.Name("Note62.drawingLeftBehind")

    /// The drafts that are on a canvas or are being recovered: no recovery takes them.
    @MainActor fileprivate static var held: Set<UUID> = []

    private let directory: URL
    private let fileExtension: String

    public init(applicationSupport: URL, vaultID: UUID) {
        self.init(
            applicationSupport: applicationSupport, vaultID: vaultID, folder: "Drawings",
            fileExtension: DrawingFile.fileExtension)
    }

    /// The drafts of another kind of file, kept the same way: the pages of a scan (``ScanDrafts``).
    init(applicationSupport: URL, vaultID: UUID, folder: String, fileExtension: String) {
        directory = VaultSupportFolder.root(applicationSupport: applicationSupport, vaultID: vaultID)
            .appendingPathComponent(folder, isDirectory: true)
        self.fileExtension = fileExtension
    }

    /// Takes the draft `id` out of the reach of the recovery (it is on screen), or gives it back.
    @MainActor func hold(_ id: UUID) { Self.held.insert(id) }
    @MainActor func release(_ id: UUID) { Self.held.remove(id) }

    fileprivate func exists(_ id: UUID) -> Bool {
        [file(id), encryptedFile(id)].contains { FileManager.default.fileExists(atPath: $0.path) }
    }

    func encryptedFile(_ id: UUID) -> URL { file(id).appendingPathExtension(LockedFile.pathExtension) }

    /// Where the protected note of an encrypted draft belongs (a path of the vault, no content).
    private func placeFile(_ id: UUID) -> URL { directory.appendingPathComponent(id.uuidString + ".place") }

    /// Where the draft is being stored right now (``StoringMark``).
    private func markFile(_ id: UUID) -> URL { directory.appendingPathComponent(id.uuidString + ".storing") }

    /// Remembers that `data`, the content of the draft `id`, is about to be written beside a note of `folder`. When the
    /// app ends before the draft is removed, the recovery finds the file there and does not store it again.
    /// `isKept`: the caller has just read the draft.
    func markStoring(_ data: Data, id: UUID, inFolder folder: String, isKept: Bool = false) {
        let mark = StoringMark(folder: folder, digest: StoringMark.digest(of: data))
        guard isKept || exists(id), let content = try? JSONEncoder().encode(mark) else { return }
        _ = write(content, to: markFile(id))
    }

    private func storingMark(_ id: UUID) -> (mark: StoringMark, date: Date)? {
        guard let data = try? Data(contentsOf: markFile(id)),
            let mark = try? JSONDecoder().decode(StoringMark.self, from: data),
            let date = try? markFile(id).resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        else { return nil }
        return (mark, date)
    }

    private func file(_ id: UUID) -> URL {
        directory.appendingPathComponent(id.uuidString + "." + fileExtension)
    }

    /// Keeps `png` as the draft `id`; `nil` (nothing drawn or nothing changed any more) removes an earlier one.
    /// Returns whether the drafts now say what was asked: `false` when the draft could not be written.
    @discardableResult
    public func keep(_ png: Data?, id: UUID) -> Bool {
        guard let png else {
            discard(id: id)
            return true
        }
        guard write(png, to: file(id)) else { return false }
        // An encrypted draft of the same drawing is older: the recovery must find the latest only.
        try? FileManager.default.removeItem(at: encryptedFile(id))
        try? FileManager.default.removeItem(at: placeFile(id))
        return true
    }

    /// ``keep(_:id:)`` for a protected place: the draft is encrypted before it is written, and a readable one of the
    /// same file is removed once that is done. Without the key nothing is written and what was there stays. `beside` is
    /// the note (or, ending with `/`, the folder) next to which the recovery makes its protected note.
    @discardableResult
    func keepEncrypted(_ png: Data?, id: UUID, beside: String, to key: LockPublicKey?) -> Bool {
        guard let png else {
            discard(id: id)
            return true
        }
        // The place first: a draft is never without it.
        // Over the limit nothing is encrypted: it takes several copies of the file in memory.
        guard png.count <= LockedAttachment.maximumPlainSize, let key,
            let encrypted = try? LockedFile.encrypt(png, to: key),
            write(Data(beside.utf8), to: placeFile(id)), write(encrypted, to: encryptedFile(id))
        else { return false }
        try? FileManager.default.removeItem(at: file(id))
        return true
    }

    private func write(_ data: Data, to url: URL) -> Bool {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        #if os(iOS)
        let options: Data.WritingOptions = [.atomic, .completeFileProtection]
        #else
        let options: Data.WritingOptions = .atomic
        #endif
        return (try? data.write(to: url, options: options)) != nil
    }

    public func discard(id: UUID) {
        try? FileManager.default.removeItem(at: file(id))
        try? FileManager.default.removeItem(at: encryptedFile(id))
        try? FileManager.default.removeItem(at: placeFile(id))
        try? FileManager.default.removeItem(at: markFile(id))
    }

    /// Stores the drafts that were left, each in a new note `name` of the Inbox. Returns the paths of the notes; a
    /// draft that cannot be stored stays for the next time.
    @MainActor
    public func recover(into session: VaultSession, name: String) async -> [String] {
        await recover(while: session, name: name) { _, data, _ in
            guard DrawingFile.drawing(in: data) != nil else { return nil }
            return try? await session.captureSources([.drawing(data, base: name)], title: name).path
        }
    }

    /// Hands every draft that nothing holds to `store` (with the extension of its file), which returns where it went;
    /// a stored draft is removed. One that was stored before the app ended is only removed.
    @MainActor
    func recover(
        while session: VaultSession, name: String, store: (UUID, Data, String) async -> String?
    ) async -> [String] {
        let files =
            (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        var notes: [String] = []
        for url in files {
            guard !["place", "storing"].contains(url.pathExtension), !session.isStopped,
                let id = UUID(uuidString: url.lastPathComponent.prefix(36).description),
                Self.held.insert(id).inserted
            else { continue }
            defer { Self.held.remove(id) }
            if let stored = storingMark(id), await session.holdsStored(stored.mark, since: stored.date) {
                discard(id: id)
                try? FileManager.default.removeItem(at: url)
                continue
            }
            if url.pathExtension == LockedFile.pathExtension {
                let place = (try? String(contentsOf: placeFile(id), encoding: .utf8)) ?? "/"
                // It is not known where a protected note belongs: the draft waits.
                session.refreshLockedFolders()
                guard !session.isProtectionUnclear(of: VaultPath.parent(of: place + "x")) else { continue }
                if let note = session.noteForKeptDrawing(ofProtected: url, beside: place, title: name) {
                    discard(id: id)
                    try? FileManager.default.removeItem(at: url)
                    notes.append(note)
                }
                continue
            }
            guard let data = try? Data(contentsOf: url) else { continue }
            markStoring(data, id: id, inFolder: session.captureFolder, isKept: true)
            guard let note = await store(id, data, url.pathExtension) else { continue }
            discard(id: id)
            try? FileManager.default.removeItem(at: url)
            notes.append(note)
        }
        return notes
    }
}

/// What tells that a draft was stored: the folder of the note it went to, and the content.
struct StoringMark: Codable, Sendable {
    var folder: String
    /// SHA-256 of the readable file.
    var digest: String

    static func digest(of data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

extension VaultSession {
    /// Whether the file of `mark` lies beside the notes of its folder, written since `date`, and one of them shows it. A
    /// file without its note does not count: the app ended before the link was written.
    func holdsStored(_ mark: StoringMark, since date: Date) async -> Bool {
        let root = vault.rootURL
        return await OffMain.job { () -> Bool in
            let folder = root.appending(path: mark.folder, directoryHint: .isDirectory)
            let since = date.addingTimeInterval(-5)
            func written(in directory: URL) -> [URL] {
                let files =
                    (try? FileManager.default.contentsOfDirectory(
                        at: directory, includingPropertiesForKeys: [.contentModificationDateKey],
                        options: [.skipsHiddenFiles])) ?? []
                return files.filter {
                    let changed = try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
                    return changed.map { $0 >= since } ?? false
                }
            }
            let attachments = folder.appending(path: AttachmentNaming.folderName, directoryHint: .isDirectory)
            // A try that failed may have left the same file under another name: any of them counts.
            let names = written(in: attachments).filter { url in
                (try? Data(contentsOf: url, options: .mappedIfSafe)).map(StoringMark.digest) == mark.digest
            }.map(\.lastPathComponent)
            guard !names.isEmpty else { return false }
            let links = names + names.compactMap { $0.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) }
            return written(in: folder).contains { url in
                guard url.pathExtension == "md", let text = try? String(contentsOf: url, encoding: .utf8) else {
                    return false
                }
                return links.contains { text.contains($0) }
            }
        }.value
    }
}

/// A drawing that is on the canvas. Its draft is kept when the app is left and when its vault is closed, and no
/// recovery takes it while the canvas is there.
@MainActor
public final class OpenDrawing {
    private let id = UUID()
    private let drafts: DrawingDrafts
    private weak var session: VaultSession?
    /// What the drawing is made for, and the note that showed it: when either is protected, the draft is encrypted.
    private let paths: [String]
    /// The folder of a drawing that becomes a note of its own; `nil` for one of a note.
    private let folder: String?
    private let picture: @MainActor () -> Data?
    private var closed = false

    /// - Parameter picture: the file of the drawing as it is now, `nil` when there is nothing worth keeping.
    public init(
        session: VaultSession, drafts: DrawingDrafts, target: String, picture: @escaping @MainActor () -> Data?
    ) {
        self.session = session
        self.drafts = drafts
        self.paths = [target] + (session.openNotePath.map { [$0] } ?? [])
        self.folder = nil
        self.picture = picture
        register(in: session)
    }

    /// A drawing that becomes a new note of `folder` (New Drawing): the note that happens to be open is not its note.
    public init(
        session: VaultSession, drafts: DrawingDrafts, newIn folder: String,
        picture: @escaping @MainActor () -> Data?
    ) {
        self.session = session
        self.drafts = drafts
        self.paths = []
        self.folder = folder
        self.picture = picture
        register(in: session)
    }

    private func register(in session: VaultSession) {
        DrawingDrafts.held.insert(id)
        session.openDrawings[id] = { [weak self] in self?.close() }
    }

    /// The note of the drawing, or the folder of one that becomes a note of its own.
    private func place() -> String {
        if let folder { return folder + "/" }
        // A drawing that is edited is the target itself: its note is the one that was open.
        let target = paths.first ?? ""
        let name = VaultPath.name(of: LockedAttachment.plainPath(of: target) ?? target)
        return name.lowercased().hasSuffix("." + DrawingFile.fileExtension) ? paths.last ?? target : target
    }

    /// Keeps the draft as the drawing is now, or removes it.
    public func keep() {
        guard !closed, let session else { return }
        session.refreshLockedFolders()
        let isProtected =
            paths.contains { session.isDrawingProtected($0) } || folder.map(session.isInLockedFolder) == true
        guard isProtected else {
            drafts.keep(picture(), id: id)
            return
        }
        session.locks.refresh()
        drafts.keepEncrypted(picture(), id: id, beside: place(), to: try? session.locks.publicKey())
    }

    /// The canvas goes away unfinished (the window shows another vault): the draft stays for the recovery.
    public func close() {
        guard !closed else { return }
        keep()
        release()
        if drafts.exists(id) { NotificationCenter.default.post(name: DrawingDrafts.leftBehind, object: nil) }
    }

    /// The drawing was stored or discarded.
    public func finish() {
        release()
        drafts.discard(id: id)
    }

    private func release() {
        closed = true
        DrawingDrafts.held.remove(id)
        session?.openDrawings[id] = nil
    }
}
