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

        let page = JournalPage(session: session, path: "Trips 2026", model: model) { _ in }
        try render("page", width: 550, page.frame(height: 200))
        try render("page-gone", width: 550, JournalPage(session: session, path: "Gone", model: model) { _ in })
    }
}
#endif
