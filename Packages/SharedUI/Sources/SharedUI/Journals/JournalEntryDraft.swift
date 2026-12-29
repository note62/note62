import Foundation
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

    public init(data: Data, fileExtension: String) {
        self.data = data
        self.fileExtension = fileExtension
    }
}

/// **New Entry** of a journal with the picked suggestions and the place (ADR 0015), by the settings of the journal.
/// Nothing is written before ``finish()``.
@MainActor
@Observable
public final class JournalEntryDraft: Identifiable {
    /// Something picked that goes into the entry; the user can take it out again.
    public struct Pick: Identifiable, Sendable {
        public enum Content: Hashable, Sendable {
            case photo(JournalPhoto)
            case text(String)
        }

        public let id = UUID()
        public let content: Content
    }

    /// What New Entry says to the user.
    public enum Notice: Equatable, Sendable {
        case failed(JournalError)
        case photoNotStored(AttachmentFailure)
        case photoUnreadable
        /// The suggestion was only a place and the journal does not record places.
        case placeNotRecorded
    }

    public var text = ""
    /// The day of the entry. The current place says nothing about an earlier day.
    public var date: JournalDate {
        didSet {
            entry.date = date
            if date != oldValue, placeSource == .current { setPlace("", from: .nothing) }
        }
    }
    public private(set) var place = ""
    public private(set) var picks: [Pick] = []
    public private(set) var notice: Notice?
    public private(set) var isWorking = false
    /// The settings of the journal, once ``load()`` has read them.
    public private(set) var settings: JournalSettings?

    /// Where the place comes from; what the user wrote is never replaced.
    private enum PlaceSource { case nothing, current, suggestion, user }

    private var placeSource = PlaceSource.nothing
    @ObservationIgnored private weak var session: VaultSession?
    @ObservationIgnored private let entry: NewJournalEntryModel
    /// The links of the pictures that are stored already, when writing the entry has failed after them.
    @ObservationIgnored private var links: [Pick.ID: String] = [:]

    init(session: VaultSession, entry: NewJournalEntryModel) {
        self.session = session
        self.entry = entry
        date = entry.date
    }

    public var journal: String { entry.journal }
    public var offersSuggestions: Bool { settings?.suggestions ?? false }
    public var recordsPlace: Bool { settings?.recordPlace ?? false }
    public var canFinish: Bool { !isWorking && (!picks.isEmpty || !text.allSatisfy(\.isWhitespace)) }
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
        for content in contents where content != .text("") && !picks.contains(where: { $0.content == content }) {
            picks.append(Pick(content: content))
        }
        guard !places.isEmpty else { return }
        if recordsPlace {
            var names: [String] = []
            for name in places where !names.contains(name) { names.append(name) }
            if placeSource != .user { setPlace(names.joined(separator: ", "), from: .suggestion) }
        } else if contents.isEmpty, notice == nil {
            notice = .placeNotRecorded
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
    }

    /// `text` on one line.
    private static func line(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    // MARK: - Writing

    /// Writes the entry and returns its path. `nil`: it failed, ``notice`` says why and everything stays in the
    /// draft. In a protected journal the entry and the pictures are encrypted before they are written.
    public func finish() async -> String? {
        guard canFinish, let session else { return nil }
        isWorking = true
        defer { isWorking = false }
        notice = nil
        // The journal may have stopped recording places meanwhile, also on another device.
        if let current = await session.journalSettings(of: journal) { settings = current }
        if picks.contains(where: { $0.content.photo != nil }) {
            guard let path = await entry.makeForPicture() else { return fail() }
            guard storePhotos(for: path, in: session) else { return nil }
        }
        entry.text = composed
        guard let path = await entry.save() else { return fail() }
        return path
    }

    /// The user left without saving: an entry that was made for a picture and stayed empty is removed.
    public func discard() async {
        guard !isWorking else { return }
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
        // The text stays here; in the entry it would keep an empty file from being removed.
        entry.text = ""
        notice = .failed(entry.error ?? .busy)
        return nil
    }

    private func storePhotos(for path: String, in session: VaultSession) -> Bool {
        for pick in picks where links[pick.id] == nil {
            guard let photo = pick.content.photo else { continue }
            let source = AttachmentSource.image(photo.data, fileExtension: photo.fileExtension)
            guard let link = session.attachmentLinks(for: [source], inNote: path) else {
                // Said in New Entry, not by the window under it.
                let failure = session.attachmentFailure
                session.attachmentFailure = nil
                notice = .photoNotStored(failure ?? AttachmentFailure(name: nil, message: ""))
                return false
            }
            links[pick.id] = link
        }
        return true
    }

    /// The text of the note: what the user wrote, the picked texts, the pictures, and the place as a property.
    private var composed: String {
        var parts = [text.replacing(/\s+$/, with: "")]
        parts += picks.compactMap(\.content.text)
        parts.append(picks.compactMap { links[$0.id] }.joined(separator: "\n"))
        let body = parts.filter { !$0.isEmpty }.joined(separator: "\n\n")
        let place = Self.line(place)
        guard recordsPlace, !place.isEmpty else { return body }
        // Text that only looks like the start of properties stays text, below the properties.
        return FrontmatterEditing.setting(.text(place), for: "place", in: body)
            ?? (["---"] + FrontmatterEditing.yamlLines(key: "place", value: .text(place)) + ["---", body])
            .joined(separator: "\n")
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
    /// New Entry of `journal`, for today.
    public func journalEntryDraft(in journal: String) -> JournalEntryDraft? {
        newJournalEntry(in: journal).map { JournalEntryDraft(session: self, entry: $0) }
    }
}
