import Foundation
import Testing

@testable import SharedUI

/// The look of the screens of the iPhone and the iPad (#1420).
@Suite("Screen looks")
struct ScreenLooksTests {
    /// Ten points a letter.
    private static func measure(_ text: String) -> Double { Double(text.count) * 10 }

    @Test("A title that fits stays")
    func fittingTitle() {
        #expect(NoteBarPath.shortened("Plan", room: 40, measure: Self.measure) == "Plan")
    }

    @Test("A long title is cut at its end to the room, without a space before the ellipsis")
    func longTitle() {
        #expect(NoteBarPath.shortened("Autumn harvest", room: 90, measure: Self.measure) == "Autumn h…")
        #expect(NoteBarPath.shortened("Autumn harvest", room: 80, measure: Self.measure) == "Autumn…")
    }

    @Test("Without a known room the title stays, a tiny room keeps one letter")
    func edges() {
        #expect(NoteBarPath.shortened("Autumn", room: 0, measure: Self.measure) == "Autumn")
        #expect(NoteBarPath.shortened("Autumn", room: 5, measure: Self.measure) == "A…")
    }

    @Test("The title is in the middle: the wider side counts twice")
    func titleRoom() {
        #expect(NoteBarPath.titleRoom(width: 400, leading: 52, trailing: 104) == 160)
        #expect(NoteBarPath.titleRoom(width: 400, leading: 104, trailing: 52) == 160)
    }

    @Test("Wrapped lines of a license are joined, short lines and blocks stay apart")
    func reflowedLicense() {
        let text = """
            ## A heading that is long enough to look like a wrapped line of text
            Permission to use, copy, modify, and distribute this software for any
            purpose with or without fee is hereby granted.

            Short title
            Copyright (c) 2026 Somebody
            - an item of a list that is long enough to look like a wrapped line
            - another item
            """
        #expect(
            ThirdPartyNotices.reflowed(text) == """
                ## A heading that is long enough to look like a wrapped line of text Permission to use, copy, \
                modify, and distribute this software for any purpose with or without fee is hereby granted.

                Short title
                Copyright (c) 2026 Somebody
                - an item of a list that is long enough to look like a wrapped line
                - another item
                """)
    }

    private static func source(_ path: String) throws -> String {
        try String(
            contentsOf: ControlRulesSourceTests.repositoryRoot.appendingPathComponent(path), encoding: .utf8)
    }

    @Test(
        "Cards name the note as the list of tasks does",
        arguments: [
            "Apps/Note62-iOS/ViewBoard.swift", "Apps/Note62-iOS/ViewCalendar.swift",
            "Apps/Note62-macOS/ViewKanbanView.swift",
        ])
    func cardsShowTheNoteName(path: String) throws {
        let text = try Self.source(path)
        #expect(!text.contains("Text(card.notePath)"))
        #expect(!text.contains("Text(verbatim: entry.notePath)"))
        #expect(text.contains("TaskNoteLink(notePath:"))
    }

    @Test("The date sheet has the colors of the theme")
    func themedDateSheet() throws {
        let text = try Self.source("Packages/EditorKit/Sources/EditorKit/Platform/DateSheet+iOS.swift")
        #expect(text.contains(".scrollContentBackground(.hidden)"))
        #expect(text.contains(".toolbarBackground(colors.bar, for: .navigationBar)"))
    }

    @Test("The empty agent panel has a button of the app")
    func agentSettingsButton() throws {
        let text = try Self.source("Apps/Note62-iOS/AgentSheet.swift")
        #expect(text.contains(#"ActionButton(title: "Open Agent Settings""#))
    }

    @Test(
        "Sheets with forms mark their buttons as sitting on cards",
        arguments: ["SettingsSheet", "SyncSheet", "ConnectServerVaultSheet", "AgentSettingsSheet", "NewVaultSheet"])
    func buttonsOnCards(sheet: String) throws {
        let text = try Self.source("Apps/Note62-iOS/\(sheet).swift")
        #expect(text.contains(#".environment(\.buttonsOnCard, true)"#))
    }
}
