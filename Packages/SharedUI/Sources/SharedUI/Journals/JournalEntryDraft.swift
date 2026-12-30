import CoreGraphics
import Foundation
import LockKit
import Observation
import VaultKit

/// What the user picked in the suggestions of the system, read into memory: a picture has no file here, so nothing
/// readable can stay on the disk (ADR 0015).
public struct JournalSuggestion: Sendable {
    /// What the system calls it.
    public var title: String
    public var photos: [JournalPhoto]
    /// Workouts in words ("Walk, 6 km").
    public var activities: [String]
    public var places: [String]
    /// A picture of it could not be read.
    public var hasUnreadablePhoto: Bool

    public init(
        title: String, photos: [JournalPhoto] = [], activities: [String] = [], places: [String] = [],
        hasUnreadablePhoto: Bool = false
    ) {
        self.title = title
        self.photos = photos
        self.activities = activities
        self.places = places
        self.hasUnreadablePhoto = hasUnreadablePhoto
    }
}

public struct JournalPhoto: Hashable, Sendable {
    public var data: Data
    public var fileExtension: String
    /// The name of a chosen file, without the extension; the attachment is named after it, otherwise after the entry.
    public var name: String?

    public init(data: Data, fileExtension: String, name: String? = nil) {
        self.data = data
        self.fileExtension = fileExtension
        self.name = name
    }

    var fileName: String? { name.map { fileExtension.isEmpty ? $0 : "\($0).\(fileExtension)" } }
}

/// **New Entry** of a journal with the photos, the picked suggestions and the place (ADR 0015), by the settings of the
/// journal: the sheet of the iPhone and iPad, and the form in the page of a journal on the Mac.
/// Nothing is written into the vault before ``finish()``; what is typed is kept on the device until then.
@MainActor
@Observable
public final class JournalEntryDraft: Identifiable {
    /// Something picked that goes into the entry; the user can take it out again.
    public struct Pick: Identifiable, Sendable {
        public enum Content: Hashable, Sendable {
            case photo(JournalPhoto)
            case text(String)
        }

        public let id: UUID
        public let content: Content
        /// A chosen photo in small, made together with its reading.
        let preview: CGImage?

        init(id: UUID = UUID(), content: Content, preview: CGImage? = nil) {
            self.id = id
            self.content = content
            self.preview = preview
        }
    }

    /// What New Entry says to the user.
    public enum Notice: Equatable, Sendable {
        case failed(JournalError)
        case photoNotStored(AttachmentFailure)
        case photoUnreadable
        /// Chosen photos that were left out.
        case photosNotAdded([AttachmentFailure])
        /// The suggestion was only a place and the journal does not record places.
        case placeNotRecorded
        /// An entry that was left unfinished is kept encrypted and the notes are locked.
        case keptEntryIsLocked
    }

    public var text = "" {
        didSet { if text != oldValue { contentDidChange() } }
    }
    /// The day of the entry. The current place says nothing about an earlier day.
    public var date: JournalDate {
        didSet {
            entry.date = date
            guard date != oldValue else { return }
            if placeSource == .current { setPlace("", from: .nothing) }
            contentDidChange()
        }
    }
    public private(set) var place = ""
    public private(set) var picks: [Pick] = [] {
        didSet { contentDidChange() }
    }
    public internal(set) var notice: Notice?
    /// The journals to choose from when the journal of the entry is not there any more (``finish(in:)``).
    public private(set) var otherJournals: [Journal] = []
    public private(set) var isWorking = false
    /// The settings of the journal, once ``load()`` has read them.
    public private(set) var settings: JournalSettings?

    /// Where the place comes from; what the user wrote is never replaced.
    enum PlaceSource: String, Codable { case nothing, current, suggestion, user }

    private(set) var placeSource = PlaceSource.nothing
    @ObservationIgnored private(set) weak var session: VaultSession?
    /// What is kept of the entry on the device (JournalEntryDraft+Keeping.swift).
    @ObservationIgnored var keeping = Keeping()
    /// What ``finish()`` writes into; a new one after an attempt that failed.
    @ObservationIgnored private var entry: NewJournalEntryModel
    /// Where the journal went while ``finish()`` was running.
    @ObservationIgnored private var movedTo: String?
    /// The chosen photos that are being read (JournalEntryDraft+Photos.swift).
    var photosBeingRead = 0
    @ObservationIgnored var photoReading: Task<Void, Never>?
    /// The pictures that the running ``finish()`` has stored.
    @ObservationIgnored private var stored: [Pick.ID: StoredPhoto] = [:]

    private struct StoredPhoto {
        let link: String
        /// The file as it is on the disk, encrypted in a protected journal.
        let path: String
        let data: Data?
    }

    init(session: VaultSession, entry: NewJournalEntryModel) {
        self.session = session
        self.entry = entry
        date = entry.date
        keeping.journal = entry.journal
    }

    public var journal: String { entry.journal }
    public var offersSuggestions: Bool { settings?.suggestions ?? false }
    public var recordsPlace: Bool { settings?.recordPlace ?? false }
    public var canFinish: Bool { !isWorking && hasTextOrPicks }
    private var hasTextOrPicks: Bool { !picks.isEmpty || !text.allSatisfy(\.isWhitespace) }
    /// Whether there is something for the entry that is not in the vault, also while it is being written.
    var isUnwritten: Bool { hasTextOrPicks || photosBeingRead > 0 }
    /// The last attempt to write the entry failed.
    private(set) var couldNotBeSaved = false
    /// Whether closing without saving loses something.
    public var hasContent: Bool { canFinish || placeSource == .user }

    public func load() async {
        settings = await session?.journalSettings(of: journal)
    }

    // MARK: - Suggestions and the place

    /// Takes what the user picked. The place goes in only when the journal records places.
    public func add(_ suggestion: JournalSuggestion) {
        guard offersSuggestions, !isWorking else { return }
        notice = suggestion.hasUnreadablePhoto ? .photoUnreadable : nil
        var contents = suggestion.photos.map { Pick.Content.photo($0) }
        contents += suggestion.activities.map { .text(Self.line($0)) }
        let places = suggestion.places.map(Self.line).filter { !$0.isEmpty }
        if contents.isEmpty, places.isEmpty, !suggestion.hasUnreadablePhoto {
            // A kind that has no form of its own here (a song, a contact): its name.
            contents = [.text(Self.line(suggestion.title))]
        }
        take(contents.map { Pick(content: $0) })
        guard !places.isEmpty else { return }
        if recordsPlace {
            var names: [String] = []
            for name in places where !names.contains(name) { names.append(name) }
            if placeSource != .user { setPlace(names.joined(separator: ", "), from: .suggestion) }
        } else if contents.isEmpty, notice == nil {
            notice = .placeNotRecorded
        }
    }

    /// The same thing twice is one.
    func take(_ new: [Pick]) {
        for pick in new where pick.content != .text("") && !picks.contains(where: { $0.content == pick.content }) {
            picks.append(pick)
        }
    }

    public func remove(_ pick: Pick.ID) {
        guard !isWorking else { return }
        picks.removeAll { $0.id == pick }
    }

    /// The place as the user writes it.
    public func writePlace(_ name: String) {
        guard name != place else { return }
        setPlace(name, from: .user)
    }

    /// Whether the position of the user may be read: only for an entry of today in a journal that records places, and
    /// only while no other place is there.
    public var wantsCurrentPlace: Bool {
        guard recordsPlace, placeSource == .nothing, let session else { return false }
        return date == JournalDate(session.now())
    }

    /// The name of the place where the user is now.
    public func offerCurrentPlace(_ name: String) {
        let name = Self.line(name)
        guard wantsCurrentPlace, !name.isEmpty else { return }
        setPlace(name, from: .current)
    }

    private func setPlace(_ name: String, from source: PlaceSource) {
        place = name
        placeSource = source
        contentDidChange()
    }

    /// Takes back what was kept on the device.
    func restore(_ kept: JournalDraftStore.Entry, picks: [Pick]) {
        if let day = JournalDate(kept.date) { date = day }
        text = kept.text
        self.picks = picks
        setPlace(kept.place, from: kept.placeSource)
    }

    /// The journal was renamed in the app.
    func follow(to journal: String) {
        guard !isWorking else {
            movedTo = journal
            return
        }
        guard let new = session?.newJournalEntry(in: journal, on: date) else { return }
        entry = new
        if case .failed(.notFound) = notice {
            notice = nil
            otherJournals = []
        }
    }

    /// `text` on one line.
    private static func line(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    // MARK: - Writing

    /// Writes the entry and returns its path. `nil`: it failed, ``notice`` says why, everything stays in the draft and
    /// nothing of it in the journal. In a protected journal the entry and the pictures are encrypted before they are
    /// written.
    public func finish() async -> String? {
        guard canFinish, let session else { return nil }
        isWorking = true
        defer { isWorking = false }
        notice = nil
        couldNotBeSaved = false
        // The journal may have stopped recording places meanwhile, also on another device.
        if let current = await session.journalSettings(of: journal) { settings = current }
        if let path = await write(in: session) {
            forgetKept(isSaved: true)
            return path
        }
        couldNotBeSaved = true
        await takeBack(in: session)
        if let movedTo, let new = session.newJournalEntry(in: movedTo, on: date) { entry = new }
        movedTo = nil
        if case .failed(.notFound) = notice {
            let gone = VaultPath.normalized(journal)
            otherJournals = await session.journalList().journals.filter { VaultPath.normalized($0.path) != gone }
        }
        return nil
    }

    /// ``finish()`` into another journal, which the user chose because the first one was renamed or deleted elsewhere.
    public func finish(in journal: String) async -> String? {
        guard canFinish, let new = session?.newJournalEntry(in: journal, on: date) else { return nil }
        entry = new
        return await finish()
    }

    private func write(in session: VaultSession) async -> String? {
        if picks.contains(where: { $0.content.photo != nil }) {
            guard let path = await entry.makeForPicture() else { return fail() }
            guard storePhotos(for: path, in: session) else { return nil }
        }
        entry.text = composed
        entry.place = recordsPlace ? place : ""
        guard let path = await entry.save() else { return fail() }
        return path
    }

    /// Removes the pictures and the empty entry of an attempt that failed, so nothing is left when the user gives up,
    /// and another attempt follows the day the user may have changed.
    private func takeBack(in session: VaultSession) async {
        for photo in stored.values {
            guard let data = photo.data else { continue }
            await session.removeFile(photo.path, ifItHolds: data)
        }
        stored = [:]
        // The text stays here; in the entry it would keep the empty file from being removed.
        entry.text = ""
        entry.place = ""
        await entry.discardIfEmpty()
        // Still there: somebody wrote into it meanwhile, so it is theirs.
        if entry.path != nil, let new = session.newJournalEntry(in: journal, on: date) { entry = new }
    }

    /// The user left without saving.
    public func discard() async {
        guard !isWorking else { return }
        forgetKept()
        await entry.discardIfEmpty()
    }

    /// The protected journal has closed: what is written is saved, encrypted, and an empty entry leaves nothing behind.
    /// Returns whether New Entry may go away; `false` when saving failed, then ``notice`` says why and everything stays.
    public func journalClosed() async -> Bool {
        if canFinish { return await finish() != nil }
        guard !isWorking else { return false }
        await discard()
        return true
    }

    private func fail() -> String? {
        notice = .failed(entry.error ?? .busy)
        return nil
    }

    private func storePhotos(for path: String, in session: VaultSession) -> Bool {
        for pick in picks {
            guard let photo = pick.content.photo else { continue }
            let source =
                photo.name.map { .named(photo.data, base: $0, fileExtension: photo.fileExtension) }
                ?? AttachmentSource.image(photo.data, fileExtension: photo.fileExtension)
            guard let plain = session.storeAttachments([source], forNote: path).first else {
                // Said in New Entry, not by the window under it.
                let failure = session.attachmentFailure
                session.attachmentFailure = nil
                // The name of a chosen file tells which photo to take out.
                notice = .photoNotStored(AttachmentFailure(name: photo.fileName, message: failure?.message ?? ""))
                return false
            }
            let file = session.isProtectedNote(path) ? LockedAttachment.protectedName(for: plain) : plain
            stored[pick.id] = StoredPhoto(
                link: AttachmentLink.text(for: plain, from: path, style: session.attachmentLinkStyle), path: file,
                data: try? Data(contentsOf: session.vault.rootURL.appendingPathComponent(file)))
        }
        return true
    }

    /// The text of the note: what the user wrote, the picked texts and the pictures.
    private var composed: String {
        var parts = [text.replacing(/\s+$/, with: "")]
        parts += picks.compactMap(\.content.text)
        parts.append(picks.compactMap { stored[$0.id]?.link }.joined(separator: "\n"))
        return parts.filter { !$0.isEmpty }.joined(separator: "\n\n")
    }
}

extension JournalEntryDraft.Pick.Content {
    public var photo: JournalPhoto? {
        if case .photo(let photo) = self { photo } else { nil }
    }

    public var text: String? {
        if case .text(let text) = self { text } else { nil }
    }
}

extension VaultSession {
    /// New Entry of `journal`, for today, or what was left unfinished in it when the app ended.
    public func journalEntryDraft(in journal: String) -> JournalEntryDraft? {
        guard let entry = newJournalEntry(in: journal) else { return nil }
        let draft = JournalEntryDraft(session: self, entry: entry)
        items.entryDrafts.append(OpenEntryDraft(draft: draft))
        draft.takeKept()
        return draft
    }
}
