import Foundation
import Testing

@testable import VaultKit

private func utc() -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
    return calendar
}

/// 2026-12-11 08:05:09 UTC
private let sample = Date(timeIntervalSince1970: 1_796_976_309)

struct NoteDatesTests {
    @Test func formatsTokens() {
        let calendar = utc()
        #expect(NoteDates.format("YYYY-MM-DD", date: sample, calendar: calendar) == "2026-12-11")
        #expect(NoteDates.format("YY/M/D", date: sample, calendar: calendar) == "26/12/11")
        #expect(NoteDates.format("HH:mm:ss", date: sample, calendar: calendar) == "08:05:09")
        #expect(NoteDates.format("H.m", date: sample, calendar: calendar) == "8.m")
    }

    @Test func keepsBracketedTextAndOtherCharacters() {
        let calendar = utc()
        #expect(NoteDates.format("[Week] YYYY (MM)", date: sample, calendar: calendar) == "Week 2026 (12)")
        #expect(NoteDates.format("[YYYY] YYYY", date: sample, calendar: calendar) == "YYYY 2026")
        #expect(NoteDates.format("YYYY [unclosed", date: sample, calendar: calendar) == "2026 [unclosed")
    }

    @Test func leapDayAndNewYearNeighbours() {
        let calendar = utc()
        let leap = calendar.date(from: DateComponents(year: 2028, month: 2, day: 28, hour: 12)) ?? sample
        #expect(
            NoteDates.format("YYYY-MM-DD", date: DailyNote.day(1, from: leap, calendar: calendar), calendar: calendar)
                == "2028-02-29")
        #expect(
            NoteDates.format("YYYY-MM-DD", date: DailyNote.day(2, from: leap, calendar: calendar), calendar: calendar)
                == "2028-03-01")
        let newYear = calendar.date(from: DateComponents(year: 2027, month: 1, day: 1, hour: 0, minute: 30)) ?? sample
        #expect(
            NoteDates.format(
                "YYYY-MM-DD", date: DailyNote.day(-1, from: newYear, calendar: calendar), calendar: calendar)
                == "2026-12-31")
    }
}

struct DailyNotePathTests {
    @Test func defaultPath() {
        #expect(DailyNote.path(for: sample, settings: VaultSettings(), calendar: utc()) == "Journal/2026-12-11.md")
    }

    @Test func customFolderAndFormatWithSubfolders() {
        let settings = VaultSettings(dailyFolder: "Daily/Notes", dailyFormat: "YYYY/MM/YYYY-MM-DD")
        #expect(DailyNote.path(for: sample, settings: settings, calendar: utc()) == "Daily/Notes/2026/12/2026-12-11.md")
        #expect(DailyNote.title(for: sample, settings: settings, calendar: utc()) == "2026-12-11")
    }

    @Test func rootFolder() {
        let settings = VaultSettings(dailyFolder: "")
        #expect(DailyNote.path(for: sample, settings: settings, calendar: utc()) == "2026-12-11.md")
    }

    @Test func dateFromPathIsTheInverse() {
        let calendar = utc()
        for settings in [
            VaultSettings(), VaultSettings(dailyFolder: "D", dailyFormat: "YYYY/MM/YYYY-MM-DD"),
            VaultSettings(dailyFolder: "", dailyFormat: "D.M.YYYY"), VaultSettings(dailyFormat: "[Day] YY-MM-DD"),
        ] {
            let path = DailyNote.path(for: sample, settings: settings, calendar: calendar)
            let found = DailyNote.date(forPath: path, settings: settings, calendar: calendar)
            #expect(found.map { DailyNote.path(for: $0, settings: settings, calendar: calendar) } == path)
        }
    }

    @Test func dateFromPathRejectsOtherNotes() {
        let calendar = utc()
        let settings = VaultSettings()
        #expect(DailyNote.date(forPath: "Journal/Ideas.md", settings: settings, calendar: calendar) == nil)
        let plain = DailyNote.date(forPath: "Journal/2026-12-11.md", settings: settings, calendar: calendar)
        #expect(plain != nil)
        #expect(
            DailyNote.date(forPath: "Journal/2026-12-11.md.n62lock", settings: settings, calendar: calendar) == plain)
        #expect(DailyNote.date(forPath: "Other/2026-12-11.md", settings: settings, calendar: calendar) == nil)
        #expect(DailyNote.date(forPath: "Journal/2026-12-11.txt", settings: settings, calendar: calendar) == nil)
        #expect(DailyNote.date(forPath: "Journal/2026-02-31.md", settings: settings, calendar: calendar) == nil)
        #expect(DailyNote.date(forPath: "Journal/2026-12-11-copy.md", settings: settings, calendar: calendar) == nil)
        #expect(DailyNote.date(forPath: "Journalx/2026-12-11.md", settings: settings, calendar: calendar) == nil)
    }

    @Test func formatWithoutAFullDateGivesNoDate() {
        let settings = VaultSettings(dailyFormat: "YYYY-MM")
        #expect(DailyNote.date(forPath: "Journal/2026-12.md", settings: settings, calendar: utc()) == nil)
    }
}

struct VaultSettingsTests {
    @Test func defaultsWithoutFile() {
        #expect(VaultSettings(json: Data()) == VaultSettings())
        #expect(VaultSettings(json: Data("[1,2]".utf8)) == VaultSettings())
    }

    @Test func readsKnownKeysAndIgnoresOthers() {
        let json = #"""
            {"dailyFolder": "Diary", "dailyFormat": "YYYY/MM/DD", "dailyTemplate": "Daily", "templatesFolder": "Tpl", "ignore": ["x"]}
            """#
        let settings = VaultSettings(json: Data(json.utf8))
        #expect(
            settings
                == VaultSettings(
                    dailyFolder: "Diary", dailyFormat: "YYYY/MM/DD", dailyTemplate: "Daily", templatesFolder: "Tpl"))
    }

    @Test func unsafeValuesFallBackOneByOne() {
        let json =
            #"{"dailyFolder": "../outside", "dailyFormat": "../YYYY", "templatesFolder": ".note62", "dailyTemplate": "  "}"#
        #expect(VaultSettings(json: Data(json.utf8)) == VaultSettings())
        let mixed = #"{"dailyFolder": "/abs", "templatesFolder": "Shablony"}"#
        let settings = VaultSettings(json: Data(mixed.utf8))
        #expect(settings.dailyFolder == "Journal")
        #expect(settings.templatesFolder == "Shablony")
    }

    @Test func loadsFromTheVaultFolder() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("note62-settings-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent(".note62"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data(#"{"dailyFolder": "Diary"}"#.utf8).write(to: root.appendingPathComponent(".note62/settings.json"))
        let vault = try Vault.open(at: root)
        #expect(VaultSettings.load(from: vault).dailyFolder == "Diary")
    }
}

struct NoteTemplateTests {
    private func render(_ text: String, title: String = "Idea", settings: VaultSettings = .init()) -> RenderedTemplate {
        NoteTemplate.render(text, title: title, date: sample, now: sample, settings: settings, calendar: utc())
    }

    @Test func fillsVariables() {
        let result = render("# {{title}}\n{{date}} {{time}}\n{{date:DD.MM.YYYY}} {{time:H:mm}}\n")
        #expect(result.text == "# Idea\n2026-12-11 08:05\n11.12.2026 8:05\n")
        #expect(result.cursorLine == nil)
        #expect(result.folder == nil)
    }

    @Test func neighbouringDaysUseTheDailyFormat() {
        let result = render(
            "[[{{yesterday}}]] | [[{{tomorrow}}]] | {{ tomorrow : DD }}",
            settings: VaultSettings(dailyFormat: "YYYY/MM-DD"))
        #expect(result.text == "[[2026/12-10]] | [[2026/12-12]] | 12")
    }

    @Test func dateFollowsTheDayOfTheNote() {
        let other = utc().date(from: DateComponents(year: 2026, month: 3, day: 1, hour: 12)) ?? sample
        let result = NoteTemplate.render(
            "{{date}} / {{time}} / {{yesterday}}", title: "t", date: other, now: sample, calendar: utc())
        #expect(result.text == "2026-03-01 / 08:05 / 2026-02-28")
    }

    @Test func unknownVariablesStayAndValuesAreNotExpandedAgain() {
        let result = render("{{nothing}} {{title}} {{Date}}", title: "{{date}}")
        #expect(result.text == "{{nothing}} {{date}} 2026-12-11")
    }

    @Test func cursorIsRemovedAndItsLineReported() {
        let result = render("# {{title}}\n\nText\n{{cursor}}\nmore {{cursor}}")
        #expect(result.text == "# Idea\n\nText\n\nmore ")
        #expect(result.cursorLine == 3)
    }

    @Test func folderKeyMovesTheNote() {
        let result = render("---\nfolder: Projects/New\ntags: [project]\n---\n# {{title}}\n")
        #expect(result.folder == "Projects/New")
        #expect(result.text == "---\ntags: [project]\n---\n# Idea\n")
    }

    @Test func frontMatterWithOnlyFolderDisappears() {
        let result = render("---\nfolder: \"Projects\"\n---\n# {{title}}\n")
        #expect(result.folder == "Projects")
        #expect(result.text == "# Idea\n")
    }

    @Test func folderOutsideTheVaultIsDroppedButStillRemoved() {
        let result = render("---\nfolder: ../../etc\n---\nbody")
        #expect(result.folder == nil)
        #expect(result.text == "body")
    }

    @Test func folderKeyOutsideFrontMatterIsText() {
        let result = render("# T\n---\nfolder: X\n---\n")
        #expect(result.folder == nil)
        #expect(result.text == "# T\n---\nfolder: X\n---\n")
    }

    @Test func templateWithoutVariablesIsUnchanged() {
        #expect(render("plain\n").text == "plain\n")
        #expect(render("").text == "")
    }
}
