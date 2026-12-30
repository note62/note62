#if canImport(AppKit)
import AppKit
import LockKit
import SwiftUI
import Testing
import VaultKit

@testable import SharedUI

/// The list, the page and the form of the journals on the Mac, rendered without a window (ADR 0015, docs/09).
@MainActor
@Suite struct JournalViewTests {
    private func session(_ folder: TempFolder) async throws -> VaultSession {
        let session = VaultSession(
            vault: try Vault.open(at: folder.url), watcherBackend: .polling(interval: 0.1), workspaceStore: nil)
        await session.start()
        return session
    }

    /// The size of the view as it is drawn. `NOTE62_PICTURES=<folder>` writes the picture there to be looked at.
    @discardableResult
    private func render(_ name: String, width: CGFloat, dark: Bool = false, _ view: some View) throws -> CGSize {
        let palette = ThemePalette(
            ActiveTheme(theme: .note62, appearance: dark ? .dark : .light, accent: nil, options: [:]))
        let renderer = ImageRenderer(
            content: view.frame(width: width).background(palette.chrome)
                .environment(\.themePalette, palette).environment(\.colorScheme, dark ? .dark : .light))
        renderer.scale = 2
        let image = try #require(renderer.cgImage)
        if let target = ProcessInfo.processInfo.environment["NOTE62_PICTURES"] {
            try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?
                .write(to: URL(fileURLWithPath: target).appendingPathComponent("\(name).png"))
        }
        return CGSize(width: image.width / 2, height: image.height / 2)
    }

    /// The same for a view with a text field of AppKit, which `ImageRenderer` does not draw. There is no window. The
    /// view disappears with the result, and the page of a journal writes its entry then.
    private func renderHosted(
        _ name: String, _ size: CGSize, dark: Bool = false, _ view: some View
    ) throws -> NSView {
        let palette = ThemePalette(
            ActiveTheme(theme: .note62, appearance: dark ? .dark : .light, accent: nil, options: [:]))
        let host = NSHostingView(
            rootView: view.frame(width: size.width, height: size.height, alignment: .top).background(palette.chrome)
                .environment(\.themePalette, palette).environment(\.colorScheme, dark ? .dark : .light))
        host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        host.frame = CGRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        let image = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: image)
        if let target = ProcessInfo.processInfo.environment["NOTE62_PICTURES"] {
            try image.representation(using: .png, properties: [:])?
                .write(to: URL(fileURLWithPath: target).appendingPathComponent("\(name).png"))
        }
        return host
    }

    private func form(_ session: VaultSession, _ model: JournalSettingsModel) -> some View {
        JournalForm(session: session, model: model, changeProtection: { _ in }, finish: { _ in }, cancel: {})
            .padding(20)
    }

    @Test func theFormShowsTheRowsThatBelongToTheProtection() async throws {
        let folder = try TempFolder()
        let session = try await session(folder)
        defer { session.stop() }
        let model = JournalSettingsModel(session: session)
        model.name = "Trips 2026"
        let open = try render("form-new", width: 500, form(session, model))
        model.protects = true
        let protected = try render("form-new-protected", width: 500, form(session, model))
        try render("form-new-protected-dark", width: 500, dark: true, form(session, model))
        // The row of the lock takes the place of the one of the agents with its note.
        #expect(protected.height < open.height)
    }

    @Test func theSwitchOfAnExistingJournalOnlyOpensTheDialogOfItsFolder() async throws {
        let folder = try TempFolder()
        try folder.write("Diary/2026-12-29.md")
        let session = try await session(folder)
        defer { session.stop() }
        let existing = JournalSettingsModel(session: session, settings: JournalSettings(path: "Diary"))
        #expect(existing.setProtection(true) == .lock(path: "Diary", isFolder: true))
        #expect(!existing.isProtected(in: session), "until the dialog has protected it")
        #expect(existing.setProtection(false) == .unlockForGood(path: "Diary", isFolder: true))

        try LockedFolderStorage(vaultRoot: folder.url).mark("Diary")
        await session.reload()
        #expect(existing.isProtected(in: session))
        #expect(existing.cannotUnprotect(in: session), "the notes are not unlocked")

        let new = JournalSettingsModel(session: session)
        #expect(new.setProtection(true) == nil)
        #expect(new.isProtected(in: session) && !new.cannotUnprotect(in: session))
    }

    /// The numbers are loaded by a task with this key. When another reading fills the list, it must run again.
    @Test func theNumbersAreLoadedAgainWhenTheListWasFilled() async throws {
        let folder = try TempFolder()
        try folder.write("Trip/2026-12-25.md", "x")
        try JournalStore(vault: try Vault.open(at: folder.url)).save(JournalSettings(path: "Trip"))
        let session = try await session(folder)
        defer { session.stop() }
        await session.waitForIndex()
        let model = JournalsModel(session: session)
        let before = JournalListKey(session, model)
        await model.refresh()
        let filled = JournalListKey(session, model)
        #expect(filled != before)
        await model.refresh()
        await model.loadEntryCount(of: try #require(model.journals.first))
        #expect(JournalListKey(session, model) == filled, "it does not run for ever")
    }

    @Test func theListAndThePageShowTheJournals() async throws {
        let folder = try TempFolder()
        let store = JournalStore(vault: try Vault.open(at: folder.url))
        for (name, entries) in [("My Journal", 1), ("Trips 2026", 3)] {
            for day in 1...entries { try folder.write("\(name)/2026-12-2\(day).md") }
            try store.save(JournalSettings(path: name))
        }
        let session = try await session(folder)
        defer { session.stop() }
        let model = JournalsModel(session: session)
        let list = JournalSidebarList(session: session, model: model, create: {}, editSettings: { _ in })
        await model.refresh()
        for journal in model.journals { await model.loadEntryCount(of: journal) }
        session.showJournal(atPath: "Trips 2026")
        #expect(try render("list", width: 210, list.rows.padding(8)).height == 16 + 3 * 24 + 2)

        // An unknown folder: the tab of a journal that was deleted outside the app.
        try render("page-gone", width: 550, await page(session, "Gone", model, nil))
    }

    // MARK: - The page

    private func page(
        _ session: VaultSession, _ path: String, _ model: JournalsModel, _ timeline: JournalTimelineModel?
    ) async -> JournalPage<Text> {
        let settings = await session.journalSettings(of: path)
        return JournalPage(session: session, path: path, model: model, timeline: timeline, settings: settings) {
            Text(verbatim: "(the panel that unlocks)")
        }
    }

    /// Reads the days and the cards, as the views do when they come on the screen.
    private func timeline(_ session: VaultSession, _ journal: String) async -> JournalTimelineModel {
        let timeline = JournalTimelineModel(
            session: session, journal: journal, today: JournalDate(year: 2026, month: 12, day: 25))
        await timeline.refresh()
        for day in timeline.days { day.entries.forEach(timeline.show) }
        await timeline.settle()
        return timeline
    }

    private func photo(_ top: CGColor, _ bottom: CGColor) throws -> [UInt8] {
        let context = try #require(
            CGContext(
                data: nil, width: 600, height: 400, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(top)
        context.fill(CGRect(x: 0, y: 160, width: 600, height: 240))
        context.setFillColor(bottom)
        context.fill(CGRect(x: 0, y: 0, width: 600, height: 160))
        let image = NSBitmapImageRep(cgImage: try #require(context.makeImage()))
        return Array(try #require(image.representation(using: .png, properties: [:])))
    }

    private func writeTrip(_ folder: TempFolder) throws {
        let sea = CGColor(red: 0.56, green: 0.77, blue: 0.91, alpha: 1)
        let sand = CGColor(red: 0.89, green: 0.81, blue: 0.62, alpha: 1)
        let dusk = CGColor(red: 0.95, green: 0.7, blue: 0.48, alpha: 1)
        try folder.writeBytes("Trip/attachments/a.png", photo(sea, sand))
        try folder.writeBytes("Trip/attachments/b.png", photo(dusk, sea))
        try folder.write(
            "Trip/2026-12-25.md",
            "---\nplace: Harbour\n---\nIn the morning along the pier to the lighthouse, so windy we could not talk. "
                + "In the afternoon soup in a small inn around the corner.\n\n![[a.png]]\n![[b.png]]\n")
        try folder.write("Trip/2026-12-25 2.md", "One more thought before I sleep.\n")
        try folder.write("Trip/2026-12-24.md", "---\nplace: Old Town\n---\nWe got lost in the lanes.\n\n![[b.png]]\n")
        try folder.write("Trip/2025-12-25.md", "Snow up to our knees and all day only a book and tea.\n")
        let many = (1...7).map { "![[\($0).png]]" }.joined(separator: "\n")
        for number in 1...7 { try folder.writeBytes("Trip/attachments/\(number).png", photo(sand, dusk)) }
        try folder.write("Trip/2026-12-23.md", "The whole day with a camera.\n\n\(many)\n")
        try JournalStore(vault: try Vault.open(at: folder.url)).save(JournalSettings(path: "Trip", recordPlace: true))
    }

    @Test func thePageShowsTheDaysAndAYearAgo() async throws {
        let folder = try TempFolder()
        try writeTrip(folder)
        try FileManager.default.createDirectory(
            at: folder.url.appendingPathComponent("Empty"), withIntermediateDirectories: false)
        try JournalStore(vault: try Vault.open(at: folder.url)).save(JournalSettings(path: "Empty"))
        let session = try await session(folder)
        defer { session.stop() }
        await session.waitForIndex()
        let model = JournalsModel(session: session)
        await model.refresh()
        let trip = await timeline(session, "Trip")
        defer { trip.stop() }
        #expect(trip.cards["Trip/2026-12-25.md"]?.card?.images.count == 2)
        let full = await page(session, "Trip", model, trip)
        for dark in [false, true] {
            try render(dark ? "timeline-dark" : "timeline", width: 620, dark: dark, full)
        }
        let empty = await timeline(session, "Empty")
        defer { empty.stop() }
        try render("timeline-empty", width: 620, await page(session, "Empty", model, empty))

        session.beginJournalEntry(in: "Trip")
        let draft = try #require(session.journalDraft(in: "Trip"))
        draft.date = try #require(JournalDate("2026-12-25"))
        let writing = await page(session, "Trip", model, trip)
        var shown = [try renderHosted("new-entry", CGSize(width: 620, height: 270), writing)]
        draft.text = "We walked to the lighthouse."
        draft.writePlace("Harbour")
        shown.append(try renderHosted("new-entry-text", CGSize(width: 620, height: 270), writing))
        let names = ["a", "b", "1", "2", "3", "4"]
        await draft.add(photos: names.map { folder.url.appendingPathComponent("Trip/attachments/\($0).png") })
        #expect(draft.picks.count == names.count)
        #expect(draft.picks.allSatisfy { $0.preview != nil })
        for dark in [false, true] {
            let name = dark ? "new-entry-photos-dark" : "new-entry-photos"
            shown.append(try renderHosted(name, CGSize(width: 620, height: 420), dark: dark, writing))
        }
        #expect(!draft.isWorking && shown.count == 4)
    }

    @Test func aClosedJournalShowsOnlyHowToUnlockIt() async throws {
        let fixture = try await JournalFixture()
        let session = fixture.session
        defer { session.stop() }
        let model = JournalsModel(session: session)
        await model.refresh()
        let trip = await timeline(session, "Trip")
        defer { trip.stop() }
        #expect(trip.phase == .locked && trip.days.isEmpty, "the notes are unlocked, the journal is not")
        let view = await page(session, "Trip", model, trip)
        try render("closed", width: 620, view.frame(height: 420))
        session.openJournal(containing: "Trip")
        #expect(await eventually { trip.phase == .shown })
        for day in trip.days { day.entries.forEach(trip.show) }
        await trip.settle()
        try render("protected-open", width: 620, view)
    }
}
#endif
