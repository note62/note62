import CoreGraphics
import Foundation
import ImageIO
import LockKit
import MarkdownKit
import Testing
import UniformTypeIdentifiers
import VaultKit

@testable import SharedUI

private let today = JournalDate(year: 2026, month: 12, day: 29)!

/// A protected journal `Trip` with a picture, beside the readable journal `Diary`; the notes are unlocked and `Trip` is
/// closed.
@MainActor
private struct TimelineFixture {
    nonisolated static let entry = "Trip/2026-12-29.md.n62lock"
    nonisolated static let old = "Trip/2024-12-29.md.n62lock"
    nonisolated static let picture = "Trip/attachments/pic.png.n62lock"

    let folder: TempFolder
    let session: VaultSession

    init() async throws {
        folder = try TempFolder()
        try folder.write("Trip/2026-12-29.md", "---\nplace: Hidden Place\n---\n\(secret)\n\n![[pic.png]]\n")
        try folder.write("Trip/2024-12-29.md", "Older \(secret)\n")
        try folder.writeBytes("Trip/attachments/pic.png", png(width: 1200, height: 600))
        try folder.write("Diary/2026-12-29.md", "Readable\n")
        try folder.write("Diary/2026-12-28.md", "Single \(secret)\n")
        session = try await makeLockSession(folder, services: lockServices())
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        for path in ["Trip", "Diary"] {
            try JournalStore(vault: session.vault).create(JournalSettings(path: path), forbidding: [])
        }
        _ = try await session.lockFolder("Trip")
        try await session.lockNote("Diary/2026-12-28.md")
        try await session.locks.unlock(password: "pw")
        await session.reload()
    }

    func model(_ journal: String = "Trip") -> JournalTimelineModel {
        JournalTimelineModel(session: session, journal: journal, today: today)
    }

    /// The timeline of the open journal with every card on the screen.
    func openTimeline() async throws -> JournalTimelineModel {
        session.openJournal(containing: Self.entry)
        let model = model()
        await model.refresh()
        for entry in model.days.flatMap(\.entries) { model.show(entry) }
        #expect(await eventually { model.cards[Self.entry]?.card?.images[Self.picture] != nil })
        #expect(await eventually { model.cards[Self.old]?.card != nil })
        return model
    }
}

private func png(width: Int, height: Int) -> [UInt8] {
    let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let data = NSMutableData()
    let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, context.makeImage()!, nil)
    CGImageDestinationFinalize(destination)
    return Array(data as Data)
}

@MainActor
private func isEmpty(_ model: JournalTimelineModel) -> Bool {
    model.phase == .locked && model.days.isEmpty && model.earlierYears.isEmpty && model.cards.isEmpty
}

/// Nothing of a closed protected journal gets to the timeline (ADR 0015).
@MainActor
@Suite struct JournalTimelineLockTests {
    @Test func theTimelineOfAClosedJournalIsEmpty() async throws {
        let fixture = try await TimelineFixture()
        defer { fixture.session.stop() }
        let model = fixture.model()
        await model.refresh()
        #expect(isEmpty(model))
        // Also for a view that asks for a card it knew.
        model.show(JournalEntry(path: TimelineFixture.entry, name: try #require(.init(fileName: "2026-12-29.md"))))
        await model.refresh()
        #expect(isEmpty(model))

        fixture.session.openJournal(containing: TimelineFixture.entry)
        #expect(await eventually { model.phase == .shown && model.cards[TimelineFixture.entry]?.card != nil })
        #expect(model.earlierYears.flatMap(\.entries).map(\.path) == [TimelineFixture.old])
    }

    @Test func theTextAndThePictureOfAClosedJournalAreNotRead() async throws {
        let fixture = try await TimelineFixture()
        defer { fixture.session.stop() }
        let session = fixture.session
        let reader = JournalReader(vault: session.vault, keys: session.locks.sessionHolder)
        // A file another app put there; it is not encrypted yet, and the journal still shows nothing.
        try fixture.folder.write("Trip/2026-12-30.md", secret)
        try fixture.folder.writeBytes("Trip/attachments/new.png", png(width: 10, height: 10))
        let texts = [TimelineFixture.entry, "Trip/2026-12-30.md"]
        let pictures = [TimelineFixture.picture, "Trip/attachments/new.png"]
        func read() -> [Bool] {
            texts.map { if case .content = reader.text(of: $0) { true } else { false } }
                + pictures.map { if case .content = reader.picture(at: $0, maxPixels: 50) { true } else { false } }
        }
        #expect(read() == [false, false, false, false])
        session.openJournal(containing: TimelineFixture.entry)
        #expect(read() == [true, true, true, true])
        #expect(session.closeJournal(containing: TimelineFixture.entry))
        #expect(read() == [false, false, false, false])
        session.openJournal(containing: TimelineFixture.entry)
        #expect(session.lockNotes())
        #expect(read() == [false, false, false, false])
    }

    @Test func aPictureOfAClosedJournalIsNotShownInAnotherOne() async throws {
        let fixture = try await TimelineFixture()
        defer { fixture.session.stop() }
        let path = "Diary/2026-12-29.md"
        try fixture.folder.write(path, "Seen ![](../Trip/attachments/pic.png)\n")
        let model = fixture.model("Diary")
        await model.refresh()
        model.show(try #require(model.days.first?.entries.first))
        #expect(await eventually { model.cards[path]?.card?.pictures == [TimelineFixture.picture] })
        await model.settle()
        #expect(model.cards[path]?.card?.images.isEmpty == true)
        // The picture comes when its journal opens, and goes and comes back with the lock.
        fixture.session.openJournal(containing: TimelineFixture.entry)
        #expect(await eventually { model.cards[path]?.card?.images.count == 1 })
        #expect(fixture.session.closeJournal(containing: TimelineFixture.entry))
        #expect(model.phase == .shown && model.cards[path]?.card?.images.isEmpty != false)
        #expect(await eventually { model.cards[path]?.card != nil })
        fixture.session.openJournal(containing: TimelineFixture.entry)
        #expect(await eventually { model.cards[path]?.card?.images.count == 1 })
    }

    /// The text was asked for while the notes were locked, and they are unlocked before the answer is shown.
    @Test func aReadThatMetTheOldLockIsDoneAgain() async throws {
        let fixture = try await TimelineFixture()
        let session = fixture.session
        defer { session.stop() }
        let single = "Diary/2026-12-28.md.n62lock"
        #expect(session.lockNotes())
        let model = fixture.model("Diary")
        await model.refresh()
        var unlocked = false
        model.afterReading = { path in
            guard path == single, !unlocked else { return }
            try? await session.locks.unlock(password: "pw")
            unlocked = true
        }
        model.show(try #require(model.days.last?.entries.first))
        #expect(await eventually { model.cards[single]?.card?.text == "Single \(secret)" })
    }

    @Test func closingDropsEverythingInTheSameTurn() async throws {
        let fixture = try await TimelineFixture()
        defer { fixture.session.stop() }
        let model = try await fixture.openTimeline()
        #expect(fixture.session.closeJournal(containing: TimelineFixture.entry))
        #expect(isEmpty(model))
        await model.refresh()
        #expect(isEmpty(model))
        // The cards that are still on the screen are read again after it opens.
        fixture.session.openJournal(containing: TimelineFixture.entry)
        #expect(await eventually { model.cards[TimelineFixture.entry]?.card != nil })
        #expect(fixture.session.lockNotes())
        #expect(isEmpty(model))
    }

    /// The journal closes after the list, the text or the picture was read, before it is shown.
    @Test(arguments: ["Trip", TimelineFixture.entry, TimelineFixture.picture])
    func aJournalThatClosesWhileItIsLoadingShowsNothing(at step: String) async throws {
        let fixture = try await TimelineFixture()
        let session = fixture.session
        defer { session.stop() }
        session.openJournal(containing: TimelineFixture.entry)
        let model = fixture.model()
        if step != "Trip" { await model.refresh() }
        var closed = false
        model.afterReading = { path in
            guard path == step, !closed else { return }
            closed = true
            // Only the gate, without telling the model: the check after the read has to notice it.
            session.vault.journalGate.close(["Trip"])
        }
        if step == "Trip" {
            await model.refresh()
            #expect(isEmpty(model))
        } else {
            model.show(try #require(model.days.first?.entries.first))
            #expect(await eventually { closed })
            await model.settle()
            #expect(model.cards[TimelineFixture.entry]?.card == nil)
        }
        #expect(closed)
        await model.refresh()
        #expect(isEmpty(model))
    }

    @Test func aReadThatIsRunningWhenTheJournalClosesDoesNotBringItBack() async throws {
        let fixture = try await TimelineFixture()
        let session = fixture.session
        defer { session.stop() }
        session.openJournal(containing: TimelineFixture.entry)
        let model = fixture.model()
        await model.refresh()
        var closed = false
        model.afterReading = { path in
            guard path == TimelineFixture.entry, !closed else { return }
            closed = session.closeJournal(containing: TimelineFixture.entry)
        }
        model.show(try #require(model.days.first?.entries.first))
        #expect(await eventually { closed })
        await model.settle()
        #expect(isEmpty(model))
    }

    @Test func aTimelineThatIsLockedShowsWhenTheProtectionIsRemovedElsewhere() async throws {
        let fixture = try await TimelineFixture()
        defer { fixture.session.stop() }
        let model = fixture.model()
        await model.refresh()
        #expect(isEmpty(model))
        // Another device removed the protection; its files come with a synchronization.
        try fixture.folder.remove(".note62/locked-folders")
        try fixture.folder.write("Trip/2026-12-30.md", "Readable")
        #expect(await eventually { model.phase == .shown && model.days.count == 3 })
    }

    /// Another device protects a folder with a picture of a card, or with the entry itself, while the card is shown; the
    /// marks come with a synchronization, and nothing is locked or closed here.
    @Test(arguments: ["Life", "Diary/Trip"])
    func whatBecomesProtectedElsewhereGoesWithTheNextRefresh(_ folder: String) async throws {
        let fixture = try await TimelineFixture()
        let session = fixture.session
        defer { session.stop() }
        let path = "Diary/Trip/2026-12-30.md"
        let picture = "Life/pic.png"
        try fixture.folder.write(path, "Seen ![](../../Life/pic.png)\n")
        try fixture.folder.writeBytes(picture, png(width: 20, height: 20))
        await session.reload()
        let model = fixture.model("Diary")
        await model.refresh()
        model.show(try #require(model.days.first?.entries.first))
        #expect(await eventually { model.cards[path]?.card?.images[picture] != nil })
        await model.settle()

        let storage = LockedFolderStorage(vaultRoot: session.vault.rootURL)
        try JournalStore(vault: session.vault).save(JournalSettings(path: folder))
        try storage.mark(folder)
        await model.refresh()
        #expect(model.phase == .shown && model.cards[path] != nil)
        #expect(model.cards[path]?.card?.images.isEmpty != false)
        #expect((model.cards[path]?.card?.text == "Seen") == (folder == "Life"))

        // The protection is taken back: the content comes back too.
        try storage.unmark(folder)
        await model.refresh()
        #expect(await eventually { model.cards[path]?.card?.images[picture] != nil })
        #expect(model.cards[path]?.card?.text == "Seen")
    }

    @Test func aLockedNoteOfAReadableJournalAsksForItself() async throws {
        let fixture = try await TimelineFixture()
        let session = fixture.session
        defer { session.stop() }
        let single = "Diary/2026-12-28.md.n62lock"
        let model = fixture.model("Diary")
        await model.refresh()
        for entry in model.days.flatMap(\.entries) { model.show(entry) }
        #expect(await eventually { model.cards[single]?.card?.text == "Single \(secret)" })
        #expect(await eventually { model.cards["Diary/2026-12-29.md"]?.card != nil })
        #expect(session.lockNotes())
        #expect(model.phase == .shown && model.cards[single]?.card == nil)
        #expect(model.cards["Diary/2026-12-29.md"]?.card?.text == "Readable")
        #expect(await eventually { if case .locked = model.cards[single] { true } else { false } })
        try await session.locks.unlock(password: "pw")
        #expect(await eventually { model.cards[single]?.card != nil })
    }

    @Test func nothingOfAProtectedJournalIsWrittenToTheDisk() async throws {
        let fixture = try await TimelineFixture()
        defer { fixture.session.stop() }
        let before = try everything(fixture.folder)
        let model = try await fixture.openTimeline()
        let card = try #require(model.cards[TimelineFixture.entry]?.card)
        #expect(card.text == secret && card.place == "Hidden Place")
        let image = try #require(card.images[TimelineFixture.picture])
        #expect(image.width == 900 && image.height == 450, "scaled down")
        #expect(try everything(fixture.folder) == before)
        #expect(filesContaining(secret, below: fixture.folder.url).isEmpty)
        model.stop()
        #expect(model.cards.isEmpty && model.days.isEmpty)
    }
}

/// The days, "A year ago" and the cards of a readable journal.
@MainActor
@Suite struct JournalTimelineTests {
    private func session(_ folder: TempFolder) async throws -> VaultSession {
        let session = try await makeLockSession(folder, services: lockServices())
        try JournalStore(vault: session.vault).save(JournalSettings(path: "Diary"))
        return session
    }

    @Test func onlyTheCardsOnTheScreenAreRead() async throws {
        let folder = try TempFolder()
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let utc = try #require(TimeZone(identifier: "UTC"))
        try await folder.writeMany(600) {
            "Diary/\(JournalDate(start.addingTimeInterval(Double($0) * 86400), in: utc)!).md"
        }
        let session = try await session(folder)
        defer { session.stop() }
        let before = try everything(folder)
        let model = JournalTimelineModel(session: session, journal: "Diary", today: today)
        var read: [String] = []
        model.afterReading = { read.append($0) }
        await model.refresh()
        #expect(model.days.count == 600 && model.cards.isEmpty && read == ["Diary"])
        // A screen of ten cards goes through a part of the journal.
        let entries = model.days.flatMap(\.entries)
        for (at, entry) in entries.prefix(60).enumerated() {
            model.show(entry)
            if at >= 10 { model.hide(entries[at - 10]) }
        }
        let visible = Set(entries[50..<60].map(\.path))
        #expect(await eventually { Set(model.cards.keys) == visible })
        await model.settle()
        #expect(Set(model.cards.keys) == visible)
        #expect(Set(read).subtracting(["Diary"]) == visible, "a card that left before it was read is not read")
        for entry in entries[50..<60] { model.hide(entry) }
        #expect(model.cards.isEmpty)
        #expect(try everything(folder) == before, "nothing is cached on the disk")
    }

    @Test func theDaysAndTheSameDayOfEarlierYearsComeFromTheNames() async throws {
        let folder = try TempFolder()
        for name in [
            "2026-12-29", "2026-12-29 2", "2026-12-30", "2025-12-29", "2025-12-29 Lake", "2025-12-28", "2027-12-29",
            "2020-02-29", "Ideas",
        ] { try folder.write("Diary/\(name).md") }
        try folder.write("Diary/Trip/2023-12-29.md")
        let session = try await session(folder)
        defer { session.stop() }
        let model = JournalTimelineModel(session: session, journal: "Diary", today: today)
        await model.refresh()
        #expect(
            model.days.map(\.date.description) == [
                "2027-12-29", "2026-12-30", "2026-12-29", "2025-12-29", "2025-12-28", "2023-12-29", "2020-02-29",
            ])
        #expect(model.days[2].entries.map(\.name.fileName) == ["2026-12-29 2.md", "2026-12-29.md"])
        #expect(model.earlierYears.map(\.date.year) == [2025, 2023])
        #expect(model.earlierYears.first?.entries.count == 2)
        model.today = JournalDate(year: 2028, month: 2, day: 29)
        #expect(model.earlierYears.map(\.date.year) == [2020])
        model.today = nil
        #expect(model.earlierYears.isEmpty)

        let gone = JournalTimelineModel(session: session, journal: "Gone", today: today)
        await gone.refresh()
        #expect(gone.phase == .failed(.notFound("Gone")))
    }

    @Test func anEntryShownTwiceStaysUntilBothCardsLeave() async throws {
        let folder = try TempFolder()
        try folder.write("Diary/2025-12-29.md", "Text")
        let session = try await session(folder)
        defer { session.stop() }
        let model = JournalTimelineModel(session: session, journal: "Diary", today: today)
        await model.refresh()
        let entry = try #require(model.earlierYears.first?.entries.first)
        model.show(entry)
        model.show(entry)
        #expect(await eventually { model.cards.count == 1 })
        model.hide(entry)
        #expect(model.cards.count == 1)
        model.hide(entry)
        #expect(model.cards.isEmpty)
    }

    @Test func theTimelineFollowsTheFiles() async throws {
        let folder = try TempFolder()
        let path = "Diary/2026-12-29.md"
        try folder.write(path, "One ![[late.png]]")
        let session = try await session(folder)
        defer { session.stop() }
        let model = JournalTimelineModel(session: session, journal: "Diary", today: today)
        await model.refresh()
        model.show(try #require(model.days.first?.entries.first))
        #expect(await eventually { model.cards[path]?.card?.text == "One" })
        #expect(model.cards[path]?.card?.pictures == [])
        try folder.writeBytes("Diary/attachments/late.png", png(width: 20, height: 20))
        #expect(await eventually { model.cards[path]?.card?.images["Diary/attachments/late.png"] != nil })
        try folder.write(path, "Two, longer than before")
        #expect(await eventually { model.cards[path]?.card?.text == "Two, longer than before" })
        try folder.write("Diary/2026-12-30.md")
        #expect(await eventually { model.days.count == 2 })
        try folder.remove(path)
        #expect(await eventually { model.days.count == 1 && model.cards.isEmpty })
    }

    @Test func aNearerPictureOfTheSameNameReplacesTheDistantOne() async throws {
        let folder = try TempFolder()
        let path = "Diary/2026-12-29.md"
        try folder.write(path, "![[pic.png]]")
        try folder.writeBytes("Life/pic.png", png(width: 20, height: 20))
        let session = try await session(folder)
        defer { session.stop() }
        let model = JournalTimelineModel(session: session, journal: "Diary", today: today)
        await model.refresh()
        model.show(try #require(model.days.first?.entries.first))
        #expect(await eventually { model.cards[path]?.card?.images["Life/pic.png"] != nil })
        try folder.writeBytes("Diary/attachments/pic.png", png(width: 30, height: 30))
        #expect(await eventually { model.cards[path]?.card?.images["Diary/attachments/pic.png"] != nil })
        #expect(model.cards[path]?.card?.images.count == 1)
    }

    @Test func aNearerPictureThatComesWhileTheTextIsReadIsTheOneShown() async throws {
        let folder = try TempFolder()
        let (path, nearer) = ("Diary/2026-12-29.md", "Diary/attachments/pic.png")
        try folder.write(path, "![[pic.png]]")
        try folder.writeBytes("Life/pic.png", png(width: 20, height: 20))
        let session = try await session(folder)
        defer { session.stop() }
        let model = JournalTimelineModel(session: session, journal: "Diary", today: today)
        await model.refresh()
        var came = false
        model.afterReading = { read in
            guard read == path, !came else { return }
            came = true
            try? folder.writeBytes(nearer, png(width: 30, height: 30))
            // The watcher reports it before the card is shown, and nothing comes after that.
            #expect(await eventually { session.root.item(at: nearer) != nil })
            try? await Task.sleep(for: .milliseconds(300))
        }
        model.show(try #require(model.days.first?.entries.first))
        #expect(await eventually { model.cards[path]?.card?.images[nearer] != nil })
        #expect(came && model.cards[path]?.card?.pictures == [nearer])
    }

    @Test func thePicturesAreInTheOrderOfTheText() {
        let source = """
            ![first][A  b] ![second](b.png) ![c][] ![d] ![again][a B] ![[e.png]]

            [d]: d.png
            [a b]: a.png
            [c]: c.png
            """
        let card = JournalCard(source) { $0.target }
        #expect(card.pictures == ["a.png", "b.png", "c.png", "d.png", "e.png"])
    }

    @Test func theCardHasPlainTextThePlaceAndThePictures() throws {
        let source = """
            ---
            id: 1
            place: " Old Town "
            ---
            # A **good** day

            Met [Ann](https://example.com/a) and [Bob][b], [b][] at [[Cafe|the cafe]] and [[Lake]].
            ![[a.png|300]] ![b](b%20c.jpg) ![web](https://example.com/x.png) ![[a.png]] ![[gone.png]] ![[doc.pdf]]
            %% hidden %%

            ```swift
            let x = 1
            ```

            [b]: https://example.com/b
            """
        let card = JournalCard(source) { $0.target == "gone.png" ? nil : "attachments/" + $0.target }
        #expect(card.place == "Old Town")
        #expect(card.pictures == ["attachments/a.png", "attachments/b c.jpg"] && card.found.last == .some(nil))
        #expect(card.text == "A good day\n\nMet Ann and Bob, b at the cafe and Lake.\n\nlet x = 1")
        #expect(JournalCard("---\nplace: [a]\n---\n") { _ in nil }.place == nil)
        #expect(JournalCard(String(repeating: "word ", count: 5000)) { _ in nil }.text.count == JournalCard.textLimit)
    }
}
