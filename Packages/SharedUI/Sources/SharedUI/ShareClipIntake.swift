import Foundation
import OSLog
import VaultKit

/// Where a shared link is written as a note: a vault session does it (``VaultSession/captureWebClip(_:)``), tests
/// use a fake.
@MainActor
public protocol WebClipWriter: AnyObject {
    /// Writes the note of `clip`; returns its vault path.
    func captureWebClip(_ clip: ShareClip) async throws -> String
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
    /// Deletes a handled record (a seam for tests; the mailbox does it).
    private let remove: (ShareClipMailbox.Entry) throws -> Void
    private let writer: @MainActor () async -> (any WebClipWriter)?
    private var watch: ShareClipMailbox.Watch?
    private var running = false
    private var again = false

    /// `writer` gives the vault to write to (`nil`: none is open and none can be opened, the records wait).
    public init(
        mailbox: ShareClipMailbox, writer: @escaping @MainActor () async -> (any WebClipWriter)?,
        remove: ((ShareClipMailbox.Entry) throws -> Void)? = nil
    ) {
        self.mailbox = mailbox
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
        var vault: (any WebClipWriter)?
        var vaultAsked = false
        for entry in mailbox.pending() {
            let clip: ShareClip
            do {
                clip = try mailbox.read(entry)
            } catch {
                reject(entry, reason: "Not a valid record: \(error)", into: &result)
                continue
            }
            guard WebClipNote.address(of: clip) != nil else {
                reject(entry, reason: "Not an http or https link.", into: &result)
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
                    let path = try await vault.captureWebClip(clip)
                    try? mailbox.markDone(entry, note: path)
                    result.written.append(path)
                }
                do {
                    try remove(entry)
                } catch {
                    let reason = error.localizedDescription
                    Self.log.error("Shared link \(entry.name, privacy: .public) was not deleted: \(reason)")
                    result.kept += 1
                }
            } catch {
                let reason = error.localizedDescription
                Self.log.error("Shared link \(entry.name, privacy: .public) was not written: \(reason)")
                result.kept += 1
            }
        }
        return result
    }

    private func reject(_ entry: ShareClipMailbox.Entry, reason: String, into result: inout Result) {
        Self.log.error("Shared link \(entry.name, privacy: .public) was set aside: \(reason, privacy: .public)")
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

    /// Writes the note of a shared link into ``webClipFolder`` (made when it is missing) by the same path as every
    /// other write of the app: the name is never taken from an existing note (a number is added), and a protected
    /// folder gets an encrypted note or nothing, never plain text. The note is not opened.
    /// - Returns: the vault path of the note.
    @discardableResult
    public func captureWebClip(_ clip: ShareClip) async throws -> String {
        guard let url = WebClipNote.address(of: clip) else { throw QuickCaptureError.empty }
        vault.refreshFolderRoles(replayingMoves: false)
        applyFolderRoles(to: loadedSettings)
        let folder = webClipFolder
        let name = WebClipNote.fileName(title: clip.title, url: url)
        return try await writeCapturedNote(title: name, text: WebClipNote.text(for: clip, url: url), folder: folder)
    }
}
