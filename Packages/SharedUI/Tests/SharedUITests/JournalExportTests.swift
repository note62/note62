#if os(macOS)
import Foundation
import PDFKit
import PreviewKit
import Testing
import VaultKit

@testable import SharedUI

@Suite struct JournalEntryHeadingTests {
    private let locale = Locale(identifier: "en_GB")

    private func added(to text: String) throws -> String {
        let name = try #require(JournalEntryName.entry(at: "Trip/2026-12-29 2.md"))
        return JournalEntryHeading.added(to: text, of: name, locale: locale)
    }

    @Test func theDateAndThePlaceComeBeforeTheText() throws {
        let day = JournalText.day(try #require(JournalDate(year: 2026, month: 12, day: 29)), locale: locale)
        #expect(day.contains("29") && day.contains("2026"))
        #expect(try added(to: "Text\n") == "\n# \(day)\n\nText\n")
        #expect(
            try added(to: "---\nplace: Oslo\nid: a\n---\nText 🏔\n")
                == "---\nplace: Oslo\nid: a\n---\n\n# \(day) – Oslo\n\nText 🏔\n")
        #expect(try added(to: "---\nplace: \"  \"\n---\nText") == "---\nplace: \"  \"\n---\n\n# \(day)\n\nText")
    }

    @Test func aPlaceIsAPlainText() throws {
        let text = try added(to: "---\nplace: \"[[Café]] *5* <b>\"\n---\n")
        #expect(text.contains(#"– \[\[Café\]\] \*5\* \<b\>"#))
    }
}

/// The export of a whole journal (ADR 0015, J9).
@MainActor
@Suite(.serialized, .timeLimit(.minutes(5))) struct JournalExportTests {
    private let theme = ActiveTheme(theme: .note62, appearance: .light, accent: nil, options: [:])

    private func text(_ url: URL) -> String { PDFDocument(url: url)?.string ?? "" }

    /// The journal `Trip` with three entries; protected, it is open.
    private struct Trip {
        let folder: TempFolder
        let session: VaultSession
        let url: URL
        let temporary: TemporaryExports

        @MainActor init(protected: Bool, photo: [UInt8]? = nil) async throws {
            folder = try TempFolder()
            try folder.write("Trip/2026-12-30.md", "The second day.\n")
            try folder.write(
                "Trip/2026-12-29.md",
                "---\nplace: \"#1 [Fjord] *north*\"\n---\nThe first day.\n\n![](attachments/photo.jpg)\n")
            try folder.write("Trip/2026-12-31.md", "The third day.\n")
            try folder.write("Trip/Plan.md", "No entry.\n")
            if let photo { try folder.writeBytes("Trip/attachments/photo.jpg", photo) }
            session = try await makeLockSession(folder, services: lockServices(), indexed: true)
            _ = try await session.locks.setUp(password: "pw", withRecovery: false)
            try JournalStore(vault: session.vault).create(JournalSettings(path: "Trip"), forbidding: [])
            if protected {
                _ = try await session.lockFolder("Trip")
                try await session.locks.unlock(password: "pw")
                session.openJournal(containing: "Trip")
            }
            await session.reload()
            url = folder.url.appendingPathComponent("Export/Trip.pdf")
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            temporary = TemporaryExports(root: folder.url.appendingPathComponent("temporary"))
        }

        @MainActor func export(
            _ theme: ActiveTheme, confirmed: Bool, progress: @escaping (Int) -> Void = { _ in }
        ) async throws {
            let host = PreviewHost()
            host.attach(session)
            try await host.writeJournal(
                "Trip", of: session, theme: theme, opensProtected: confirmed, to: url, temporary: temporary,
                progress: progress)
        }

        /// Nothing is left of the export but what lies at `url`.
        func leavesNothing() -> Bool {
            let files = (try? FileManager.default.contentsOfDirectory(atPath: temporary.root.path)) ?? []
            return files.isEmpty
        }
    }

    @Test(arguments: [false, true]) func everyEntryIsInThePDFWithItsHeadingAndPhoto(protected: Bool) async throws {
        let hue = 0.6
        let trip = try await Trip(protected: protected, photo: try JournalPDFExportTests.photo(hue: hue))
        defer { trip.session.stop() }
        #expect(trip.folder.exists("Trip/2026-12-29.md") == !protected)
        #expect(trip.folder.exists("Trip/attachments/photo.jpg") == !protected)
        #expect(trip.session.journalExportNeedsConfirmation("Trip") == protected)
        try await trip.export(theme, confirmed: protected)

        let document = try #require(PDFDocument(url: trip.url))
        #expect(document.pageCount == 3)
        for (index, part) in ["The first day.", "The second day.", "The third day."].enumerated() {
            let page = document.page(at: index)?.string ?? ""
            let date = try #require(JournalDate(year: 2026, month: 12, day: 29 + index))
            #expect(page.contains(part) && page.contains(JournalText.day(date, locale: .current)), "\(page)")
        }
        #expect(document.page(at: 0)?.string?.contains("#1 [Fjord] *north*") == true)
        let photo = try JournalPDFExportTests.photos(on: try #require(document.page(at: 0)))
        #expect(abs((photo?.hue ?? 0) - hue) < 0.02)
        // The photo of 12 megapixels went in smaller, also the protected one.
        let size = try #require(trip.url.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        #expect(size < 1_300_000, "\(size)")
        #expect(trip.leavesNothing())
    }

    @Test func aClosedJournalIsNotExported() async throws {
        let trip = try await Trip(protected: true)
        defer { trip.session.stop() }
        #expect(trip.session.canExportJournal("Trip"))
        #expect(trip.session.closeJournal(containing: "Trip"))
        #expect(!trip.session.canExportJournal("Trip") && trip.session.locks.state == .unlocked)
        await #expect(throws: JournalPDFError.journalClosed) { try await trip.export(theme, confirmed: true) }
        #expect(!FileManager.default.fileExists(atPath: trip.url.path) && trip.leavesNothing())
    }

    /// With the journal alone and with all notes; also when the journal is opened again at once.
    @Test(arguments: ["journal", "notes", "reopened"])
    func anExportStopsWhenTheJournalCloses(how: String) async throws {
        let trip = try await Trip(protected: true)
        defer { trip.session.stop() }
        try Data("old".utf8).write(to: trip.url)
        var done: [Int] = []
        await #expect(throws: JournalPDFError.journalClosed) {
            try await trip.export(theme, confirmed: true) { count in
                done.append(count)
                // The first entry lies in the temporary folder.
                #expect(!trip.leavesNothing())
                if how == "notes" { trip.session.lockNotes() } else { trip.session.closeJournal(containing: "Trip") }
                if how == "reopened" { trip.session.openJournal(containing: "Trip") }
            }
        }
        #expect(done == [1])
        #expect(try Data(contentsOf: trip.url) == Data("old".utf8))
        #expect(
            try FileManager.default.contentsOfDirectory(atPath: trip.url.deletingLastPathComponent().path).count == 1)
        #expect(trip.leavesNothing())
    }

    /// The last look at the journal comes after the file was copied beside its place.
    @Test func aJournalThatClosesAtTheEndLeavesTheOldFile() throws {
        let folder = try TempFolder()
        try folder.write("new.pdf", "new")
        try folder.write("Trip.pdf", "old")
        #expect(throws: JournalPDFError.journalClosed) {
            try JournalPDFExport.place(
                folder.url.appendingPathComponent("new.pdf"), at: folder.url.appendingPathComponent("Trip.pdf"),
                mayExport: { false })
        }
        #expect(try Data(contentsOf: folder.url.appendingPathComponent("Trip.pdf")) == Data("old".utf8))
        #expect(!folder.exists("new.pdf"))
    }

    @Test func withoutTheConfirmationNothingProtectedIsExported() async throws {
        let trip = try await Trip(protected: true)
        defer { trip.session.stop() }
        await #expect(throws: JournalPDFError.protectedEntry("Trip/2026-12-31.md.n62lock")) {
            try await trip.export(theme, confirmed: false)
        }
        #expect(!FileManager.default.fileExists(atPath: trip.url.path) && trip.leavesNothing())
    }

    /// The lock of the notes has nothing to do with a journal without protection, but an entry protected on its own is
    /// not left out in silence.
    @Test func aReadableJournalNeedsNoKey() async throws {
        let trip = try await Trip(protected: false)
        defer { trip.session.stop() }
        trip.session.lockNotes()
        #expect(trip.session.canExportJournal("Trip"))
        try await trip.export(theme, confirmed: false) { _ in trip.session.lockNotes() }
        #expect(text(trip.url).contains("The third day."))

        try await trip.session.lockNote("Trip/2026-12-30.md")
        await #expect(throws: JournalPDFError.protectedEntry("Trip/2026-12-30.md.n62lock")) {
            try await trip.export(theme, confirmed: false)
        }
        #expect(text(trip.url).contains("The third day."))
    }

    @Test func whatIsTypedAndNotSavedYetIsExported() async throws {
        let trip = try await Trip(protected: true)
        defer { trip.session.stop() }
        let entry = "Trip/2026-12-30.md.n62lock"
        trip.session.open(entry)
        #expect(await eventually { trip.session.openNote?.path == entry })
        let buffer = FakeBuffer()
        let note = try #require(trip.session.openNote)
        note.editor.attach(buffer)
        buffer.type("just-typed", in: note)
        #expect(try await trip.session.journalEntryText(entry, opensProtected: true).contains("just-typed"))
        await #expect(throws: JournalPDFError.journalClosed) {
            try await trip.session.journalEntryText(entry, opensProtected: false)
        }
        // The note was left and its save failed: the editor that is kept has the newest text.
        trip.session.unsavedClosedNotes.append(note)
        trip.session.openNote = nil
        trip.session.note = .none
        #expect(try await trip.session.journalEntryText(entry, opensProtected: true).contains("just-typed"))
    }

    /// The window that did not change the entry has the older text.
    @Test func theTextOfTheWindowWithTheChangeIsExported() async throws {
        let trip = try await Trip(protected: true)
        defer { trip.session.stop() }
        let second = try await makeLockSession(trip.folder, services: lockServices())
        defer { second.stop() }
        try await second.locks.unlock(password: "pw")
        let entry = "Trip/2026-12-30.md.n62lock"
        for window in [trip.session, second] {
            window.open(entry)
            #expect(await eventually { window.openNote?.path == entry })
        }
        let note = try #require(second.openNote)
        let buffer = FakeBuffer()
        note.editor.attach(buffer)
        buffer.type("just-typed", in: note)
        #expect(try await trip.session.journalEntryText(entry, opensProtected: true).contains("just-typed"))
    }

    /// An export that was stopped does not go on when the journal is opened again while its file is being placed.
    @Test func aStoppedExportDoesNotGoOnWhenTheJournalOpensAgain() async throws {
        let trip = try await Trip(protected: true)
        defer { trip.session.stop() }
        let vault = trip.session.vault
        let permit = JournalExportPermit { !vault.isInClosedJournal("Trip") }
        #expect(permit.isValid())
        let stopObserving = trip.session.locks.onLocked { _ = permit.isValid() }
        defer { stopObserving() }
        trip.session.closeJournal(containing: "Trip")
        trip.session.openJournal(containing: "Trip")
        #expect(trip.session.canExportJournal("Trip") && !permit.isValid())
        try trip.folder.write("new.pdf", "new")
        #expect(throws: JournalPDFError.journalClosed) {
            try JournalPDFExport.place(
                trip.folder.url.appendingPathComponent("new.pdf"), at: trip.url, mayExport: permit.isValid)
        }
        #expect(!FileManager.default.fileExists(atPath: trip.url.path))
    }

    @Test func aFailureIsToldAndTheNextExportWorks() async throws {
        let trip = try await Trip(protected: false)
        defer { trip.session.stop() }
        let host = PreviewHost()
        host.attach(trip.session)
        let model = JournalExportModel()
        let request = JournalExportRequest(journal: "Trip", theme: theme, confirmed: false)
        let missing = trip.folder.url.appendingPathComponent("missing/Trip.pdf")
        #expect(await !model.export(request, of: trip.session, host: host, to: missing))
        #expect(model.failure?.isEmpty == false && !model.isBusy)
        #expect(await model.export(request, of: trip.session, host: host, to: trip.url))
        #expect(text(trip.url).contains("The first day."))
    }
}
#endif
