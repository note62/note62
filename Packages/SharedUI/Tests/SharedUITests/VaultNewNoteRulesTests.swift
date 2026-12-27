import Foundation
import IndexKit
import SyncKit
import Testing
import VaultKit

@testable import SharedUI

/// What the app tells the engine about a note created on two devices (docs/06, "A note created on two devices").
@Suite struct VaultNewNoteRulesTests {
    private static let path = "Daily/2026-12-27.md"

    private func vault(_ folder: TempFolder, template: String? = nil) throws -> Vault {
        var settings = #"{"dailyFolder": "Daily""#
        if let template {
            try write(template, to: "Templates/Day.md", in: folder)
            settings += #", "dailyTemplate": "Templates/Day.md""#
        }
        try write(settings + "}", to: ".note62/settings.json", in: folder)
        return try Vault.open(at: folder.url)
    }

    private func write(_ text: String, to path: String, in folder: TempFolder) throws {
        let url = folder.url.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    /// What `openDailyNote` writes without a template.
    private func created(forWriting: Bool = true) -> String {
        DailyNoteStart.make(title: "2026-12-27", template: nil, forWriting: forWriting).withStableID().text
    }

    @Test func twoCreationsDifferOnlyInTheirID() throws {
        let folder = try TempFolder()
        let rules = VaultNewNoteRules.make(try vault(folder))
        let one = created()
        let two = created()
        #expect(one != two)
        #expect(rules.withoutID(one) == rules.withoutID(two))
        #expect(rules.id(one) != nil && rules.id(one) != rules.id(two))
        #expect(rules.id("# no ID\n") == nil)
        #expect(rules.withoutID(one) != rules.withoutID(one + "text\n"))
    }

    /// Only the value of the ID is taken over from the other version, every other byte stays.
    @Test func theIDOfAnotherVersionIsPutInPlaceOfTheOwnOne() throws {
        let folder = try TempFolder()
        let rules = VaultNewNoteRules.make(try vault(folder))
        let mine = created() + "Bought milk.\n"
        let server = created()
        let own = try #require(rules.id(mine))
        let other = try #require(rules.id(server))
        #expect(rules.withIDOf(mine, server) == mine.replacingOccurrences(of: own, with: other))
        // A form the app does not write cannot be taken over, nor replaced.
        let quoted = server.replacingOccurrences(of: other, with: "\"" + other + "\"")
        #expect(rules.withIDOf(mine, quoted) == nil)
        #expect(rules.withIDOf("# no ID\n", server) == nil)
        #expect(rules.withIDOf(mine, "# no ID\n") == nil)
    }

    @Test(arguments: [true, false])
    func aNewDailyNoteIsUntouched(forWriting: Bool) async throws {
        let folder = try TempFolder()
        let rules = VaultNewNoteRules.make(try vault(folder))
        let text = created(forWriting: forWriting)
        #expect(await rules.isUntouched(Self.path, text))
        #expect(await !rules.isUntouched(Self.path, text + "Bought milk.\n"))
        // Not a daily note of that day.
        #expect(await !rules.isUntouched("Daily/2026-12-28.md", text))
        #expect(await !rules.isUntouched("Notes/2026-12-27.md", text))
    }

    @Test func aDailyNoteFromTheTemplateIsUntouchedUntilTheTemplateChanges() async throws {
        let folder = try TempFolder()
        let template = "---\ntags: day\n---\n# {{title}}\n\n- [ ] {{cursor}}\n"
        let rules = VaultNewNoteRules.make(try vault(folder, template: template))
        let day = try #require(DailyNote.date(forPath: Self.path, settings: VaultSettings(dailyFolder: "Daily")))
        let rendered = NoteTemplate.render(template, title: "2026-12-27", date: day, now: day)
        let text = DailyNoteStart.make(title: "2026-12-27", template: rendered, forWriting: true).withStableID().text
        #expect(await rules.isUntouched(Self.path, text))
        #expect(await !rules.isUntouched(Self.path, created()))
        try write("# {{title}} changed\n", to: "Templates/Day.md", in: folder)
        #expect(await !rules.isUntouched(Self.path, text))
    }

    @Test func aMissingTemplateLeavesNothingUntouched() async throws {
        let folder = try TempFolder()
        let rules = VaultNewNoteRules.make(try vault(folder, template: "# {{title}}\n"))
        try FileManager.default.removeItem(at: folder.url.appendingPathComponent("Templates/Day.md"))
        #expect(await !rules.isUntouched(Self.path, created()))
    }

    @Test func aLinkInAnotherNoteUsesTheID() async throws {
        let folder = try TempFolder()
        let rules = VaultNewNoteRules.make(try vault(folder))
        let id = "3f2a9c1e-0000-4000-8000-000000000001"
        try write("---\nid: \(id)\n---\n", to: Self.path, in: folder)
        // Its own frontmatter is no link.
        #expect(await !rules.isLinked(Self.path, id))
        try write("[day](note62://open?vault=x&note=\(id.uppercased()))\n", to: "Links.md", in: folder)
        #expect(await rules.isLinked(Self.path, id))
        #expect(await !rules.isLinked(Self.path, "3f2a9c1e-0000-4000-8000-000000000002"))
    }

    /// A link spells an ID the way the app writes it (`NoteLink`), also one with other characters than a UUID has.
    @Test func aLinkToAnIDOfTheUserIsFoundAsTheAppEncodesIt() async throws {
        let folder = try TempFolder()
        let rules = VaultNewNoteRules.make(try vault(folder))
        let link = try #require(NoteLink(vaultID: UUID(), noteID: "day-1 x/y"))
        try write("[day](\(link.urlString))\n", to: "Links.md", in: folder)
        #expect(await rules.isLinked(Self.path, "day-1 x/y"))
    }

    /// The moment of the creation is unknown: a time written there may be the user's own.
    @Test(arguments: ["{{ Time }}", "{{date:HH:mm}}", "{{date:YYYY-MM-DD ss}}"])
    func aTemplateWithTheTimeLeavesNothingUntouched(variable: String) async throws {
        let folder = try TempFolder()
        let template = "# {{title}} \(variable)\n"
        let rules = VaultNewNoteRules.make(try vault(folder, template: template))
        let day = try #require(DailyNote.date(forPath: Self.path, settings: VaultSettings(dailyFolder: "Daily")))
        let rendered = NoteTemplate.render(template, title: "2026-12-27", date: day, now: day)
        let text = DailyNoteStart.make(title: "2026-12-27", template: rendered, forWriting: true).withStableID().text
        #expect(await !rules.isUntouched(Self.path, text))
    }

    @Test func aFolderThatCannotBeListedMayHoldALink() async throws {
        let folder = try TempFolder()
        let rules = VaultNewNoteRules.make(try vault(folder))
        try write("text\n", to: "Closed/Note.md", in: folder)
        let closed = folder.url.appendingPathComponent("Closed").path
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: closed)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: closed) }
        #expect(await rules.isLinked(Self.path, "3f2a9c1e-0000-4000-8000-000000000001"))
    }

    /// Only the value of the ID is left out of the comparison: whatever else is on its line stays.
    @Test func nothingButTheValueOfTheIDIsLeftOut() async throws {
        let folder = try TempFolder()
        let rules = VaultNewNoteRules.make(try vault(folder))
        let text = created()
        let id = try #require(rules.id(text))
        let commented = text.replacingOccurrences(of: id, with: id + " # mine")
        #expect(rules.withoutID(commented) != rules.withoutID(text))
        #expect(await !rules.isUntouched(Self.path, commented))
        let windows = text.replacingOccurrences(of: "\n", with: "\r\n")
        #expect(rules.withoutID(windows) != rules.withoutID(text))
        // A form the app does not write is compared as it is.
        let quoted = text.replacingOccurrences(of: id, with: "\"" + id + "\"")
        #expect(rules.withoutID(quoted) == quoted)
    }

    @Test(arguments: ["{", #"["list"]"#])
    func damagedSettingsLeaveNothingUntouched(settings: String) async throws {
        let folder = try TempFolder()
        let rules = VaultNewNoteRules.make(try vault(folder))
        let text = created()
        // Valid under the default settings, which a fallback would give.
        let path = DailyNote.path(
            for: try #require(DailyNote.date(forPath: Self.path, settings: VaultSettings(dailyFolder: "Daily"))),
            settings: VaultSettings())
        try write(settings, to: ".note62/settings.json", in: folder)
        #expect(await !rules.isUntouched(path, text))
    }

    @Test func unreadableSettingsLeaveNothingUntouched() async throws {
        let folder = try TempFolder()
        let rules = VaultNewNoteRules.make(try vault(folder))
        let text = created()
        // Valid under the default settings, which a fallback would give.
        let path = DailyNote.path(
            for: try #require(DailyNote.date(forPath: Self.path, settings: VaultSettings(dailyFolder: "Daily"))),
            settings: VaultSettings())
        let file = folder.url.appendingPathComponent(".note62/settings.json").path
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file) }
        #expect(await !rules.isUntouched(path, text))
    }
}
