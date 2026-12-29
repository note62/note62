import Foundation
import Observation

/// The state of the quick capture (docs/09, "Rychlé zachycení") behind the "+" of the phone and the tablet: which
/// text sheet is open, the draft in it, the last failure and the confirmation. The views only show it. The
/// rule that matters: nothing the user gave is dropped silently. A text stays in its sheet until it is written,
/// and every failure (a write, a picker, the camera, the scanner, a new note) ends in ``failure``.
@MainActor @Observable
public final class QuickCaptureModel {
    /// What a text becomes.
    public enum TextKind: String, Sendable, Equatable, Identifiable, Codable {
        case inbox
        case task

        public var id: Self { self }
    }

    /// The titles of the notes made by a capture (localized by the app).
    public struct Titles: Sendable {
        public var quickNote: String
        public var photo: String
        public var scan: String

        public init(quickNote: String, photo: String, scan: String) {
            self.quickNote = quickNote
            self.photo = photo
            self.scan = scan
        }
    }

    /// The text sheet that is open (`nil`: none).
    public var textKind: TextKind? {
        didSet { if textKind == nil, oldValue != nil { discardStoredDraft() } }
    }
    /// The text in the sheet: kept until it is written, also after a failure, so it can be saved again.
    public var draft = "" {
        didSet { if draft != oldValue { scheduleDraftStore() } }
    }
    /// What went wrong last; cleared by the next capture or by ``dismissFailure()``.
    public private(set) var failure: QuickCaptureError?
    /// The name of the folder the last capture was written to (shown as a confirmation for a moment).
    public private(set) var saved: String?
    /// Whether a text or a scan is being written (a second save is ignored meanwhile).
    public internal(set) var isSaving = false
    /// The scan that waits for the answer where it goes.
    public internal(set) var pendingScan: PendingScan?
    /// Why the pending scan could not be stored.
    public internal(set) var scanFailure: QuickCaptureError?
    /// Where the last scan went (shown as a confirmation for a moment).
    public internal(set) var storedScan: StoredScan?
    /// Where a pending scan is kept on the device; `nil`: it is only in memory.
    let scans: ScanDrafts?
    /// Where a photo that cannot be written now is kept; `nil`: nowhere.
    let photos: CaptureDrafts?

    /// Called right after the draft is taken, before it is written: a seam for tests that type during the write.
    var afterSnapshot: (@MainActor () -> Void)?

    let session: VaultSession
    let titles: Titles
    /// Where the draft is kept on the device; `nil`: it is only in memory.
    let drafts: CaptureDraftStore?
    /// The file of the draft of the open sheet, once it has one.
    @ObservationIgnored var draftFile: URL?
    /// How long typing pauses before the draft is stored.
    let draftDelay: Duration
    /// A seam for tests: how the draft of this vault may be stored.
    @ObservationIgnored var draftSeal: @MainActor () async -> CaptureDraftSeal = { .plain }
    @ObservationIgnored var draftTimer: Task<Void, Never>?
    /// Counts what makes a store that waits for the key outdated.
    @ObservationIgnored var draftRevision = 0

    public init(
        session: VaultSession, titles: Titles, drafts: CaptureDraftStore? = nil, scans: ScanDrafts? = nil,
        photos: CaptureDrafts? = nil, draftDelay: Duration = .seconds(1)
    ) {
        self.session = session
        self.titles = titles
        self.drafts = drafts
        self.scans = scans
        self.photos = photos
        self.draftDelay = draftDelay
        draftSeal = { await Self.seal(of: session) }
        watchProtection()
    }

    // MARK: Text

    /// Opens the sheet for a text of `kind` with an empty draft.
    public func beginText(_ kind: TextKind) {
        draft = ""
        failure = nil
        textKind = kind
    }

    /// Closes the sheet and throws the draft away (the user cancelled).
    public func cancelText() {
        textKind = nil
        draft = ""
        failure = nil
    }

    /// Writes the draft. The sheet closes only when it was written; on a failure it stays open with the text and
    /// the failure, and an empty draft changes nothing.
    public func submitText() async {
        guard let kind = textKind, !isSaving else { return }
        isSaving = true
        failure = nil
        defer { isSaving = false }
        // What was sent. The draft may change while the write runs; only what was sent is taken off it.
        let sent = draft
        afterSnapshot?()
        do {
            switch kind {
            case .inbox: try await session.captureToInbox(sent, fallbackTitle: titles.quickNote)
            case .task: try await session.captureTask(sent)
            }
            saved = savedName
            let left = QuickCapture.draft(after: sent, current: draft)
            draft = left.text
            if left.close { textKind = nil }
        } catch {
            record(error)
        }
    }

    /// What was typed after `sent` (the whole `draft` when it does not start with it: nothing is dropped).
    static func remainder(of draft: String, after sent: String) -> String {
        QuickCapture.draft(after: sent, current: draft).text
    }

    // MARK: Files and notes

    /// Stores a photo as an attachment of a new note in the Inbox folder. `isOnlyCopy`: it was just taken and exists
    /// nowhere else, so when it cannot be written now it is kept on the device and stored later.
    public func savePhoto(_ data: Data, fileExtension: String, isOnlyCopy: Bool = false) async {
        guard !data.isEmpty else { return }
        let source = AttachmentSource.image(data, fileExtension: fileExtension)
        await run {
            do {
                _ = try await self.session.captureToInbox(source, title: self.titles.photo)
            } catch {
                guard isOnlyCopy, let photos = self.photos, photos.keep(source, for: self.session) else { throw error }
                throw QuickCaptureError.failed(message: VaultSession.captureKeptMessage)
            }
        }
    }

    /// Makes a new note with `make` (which says whether it did); a note that could not be made is a failure, not
    /// silence.
    public func newNote(_ make: () async -> Bool) async {
        failure = nil
        if await !make() { failure = .failed(message: "") }
    }

    /// Reports a failure that happened before the vault was reached (a picker, the camera, the scanner).
    public func report(_ message: String) {
        failure = .failed(message: message)
    }

    public func dismissFailure() { failure = nil }

    func report(_ error: QuickCaptureError) { record(error) }

    public func dismissSaved() { saved = nil }

    // MARK: -

    private var savedName: String { VaultSession.displayName(ofCaptureFolder: session.captureFolder) }

    private func run<T>(_ work: () async throws -> T) async {
        failure = nil
        do {
            _ = try await work()
            saved = savedName
        } catch {
            record(error)
        }
    }

    private func record(_ error: Error) {
        guard let error = error as? QuickCaptureError else {
            failure = .failed(message: error.localizedDescription)
            return
        }
        if error != .empty { failure = error }
    }
}

extension VaultSession {
    /// The last component of the capture folder (`Inbox`, or the name of the folder with the role).
    nonisolated static func displayName(ofCaptureFolder folder: String) -> String {
        (folder as NSString).lastPathComponent
    }
}
