import Foundation
import TasksKit
import Testing
import VaultKit

@testable import IndexKit

struct SampleVaultTests {
    let env: TestVault
    let index: VaultIndex
    let indexer: VaultIndexer

    init() async throws {
        env = try TestVault(copying: TestVault.sampleVault)
        index = try env.openIndex()
        indexer = VaultIndexer(vault: env.vault, index: index)
        try await indexer.sync()
    }

    @Test func indexesEveryNoteAndAttachment() async throws {
        let stats = try await index.stats()
        let tree = try env.vault.scan()
        #expect(stats.notes == tree.notes.count)
        #expect(stats.attachments == tree.files.count - tree.notes.count)
        #expect(stats.tasks > 20)
        #expect(stats.links > 40)
    }

    @Test func secondRunChangesNothing() async throws {
        let report = try await indexer.sync()
        #expect(!report.changedAnything)
    }

    @Test func titleComesFromFrontmatterThenHeadingThenName() async throws {
        let frontmatter = try #require(await index.note(atPath: "format/Frontmatter.md"))
        #expect(frontmatter.title == "Plný frontmatter (přepsaný název)")
        #expect(frontmatter.frontmatterJSON?.contains("\"priority\":2") == true)
        let heading = try #require(await index.note(atPath: "Resources/Český název s diakritikou.md"))
        #expect(heading.title == "Český název s diakritikou")
        let named = try #require(await index.note(atPath: "format/Bez frontmatteru.md"))
        #expect(!named.title.isEmpty)
    }

    // MARK: Search

    @Test func searchIgnoresDiacriticsAndCase() async throws {
        let plain = try await index.search("zlutoucky kun")
        let accented = try await index.search("ŽLUŤOUČKÝ kůň")
        #expect(plain.map(\.note.path).contains("Resources/Český název s diakritikou.md"))
        #expect(accented.map(\.note.path) == plain.map(\.note.path))
    }

    @Test func searchFindsDecomposedText() async throws {
        try env.write("nfd.md", "# NFD\n\nzlute\u{301} kun\u{030C} u\u{301}kol\n")
        try await indexer.apply([.changed("nfd.md")])
        let hits = try await index.search("úkol")
        #expect(hits.contains { $0.note.path == "nfd.md" })
    }

    @Test func snippetHighlightsTheMatch() async throws {
        let hit = try #require(await index.search("ďábelské").first)
        let highlighted = hit.snippet.highlights.map { String(hit.snippet.text[$0]) }
        #expect(highlighted == ["ďábelské"])
    }

    @Test func searchPrefixAndPhrase() async throws {
        #expect(try await index.search("zlutou").map(\.note.path).contains("Resources/Český název s diakritikou.md"))
        #expect(try await index.search("zlutou", prefixLast: false).isEmpty)
        #expect(
            try await index.search("\"kůň úpěl\"").map(\.note.path).contains("Resources/Český název s diakritikou.md"))
        #expect(try await index.search("\"úpěl kůň\"").isEmpty)
    }

    @Test func searchSurvivesSyntaxCharacters() async throws {
        for query in ["\"", "\"\"", "a OR", "NEAR(", "*", "-", "title:", "c++ (", "   ", "'"] {
            _ = try await index.search(query)
        }
    }

    @Test func searchInFolder() async throws {
        let all = try await index.search("kolo")
        let folder = try await index.search("kolo", folder: "Projects/Kolo")
        #expect(!folder.isEmpty)
        #expect(folder.allSatisfy { $0.note.path.hasPrefix("Projects/Kolo/") })
        #expect(all.count > folder.count)
    }

    // MARK: Links

    @Test func linksAreResolved() async throws {
        let note = try #require(await index.note(atPath: "format/Odkazy.md"))
        let links = try await index.links(fromNote: note.id)
        let service = try #require(await index.note(atPath: "Projects/Kolo/Servis kola.md"))
        let byName = links.filter { $0.target == "Servis kola" && $0.kind == .wikilink }
        #expect(byName.count >= 3)
        #expect(byName.allSatisfy { $0.resolution == .note(service.id) })
        // case, `.md` and spaces do not matter
        #expect(links.first { $0.target == "servis kola" }?.resolution == .note(service.id))
        #expect(links.first { $0.target == "Servis kola.md" }?.resolution == .note(service.id))
        // an alias, a path and an attachment
        let sport = try #require(await index.note(atPath: "Areas/Sport.md"))
        _ = sport
        #expect(links.first { $0.target == "Údržba kola" }?.resolution != .unresolved)
        let kolo = try #require(await index.note(atPath: "Projects/Kolo/Plan.md"))
        #expect(links.first { $0.target == "Projects/Kolo/Plan" }?.resolution == .note(kolo.id))
        #expect(
            links.first { $0.target == "Kolo schema-2026-12-10-1530.png" }?.resolution
                == .attachment("attachments/Kolo schema-2026-12-10-1530.png"))
        // a link to the note itself
        #expect(
            links.first { $0.target.isEmpty && $0.heading == "Wiki odkazy (vyřešené)" }?.resolution == .note(note.id))
    }

    @Test func ambiguousAndUnresolvedLinks() async throws {
        let note = try #require(await index.note(atPath: "format/Odkazy.md"))
        let links = try await index.links(fromNote: note.id)
        #expect(links.first { $0.target == "Plan" }?.resolution == .ambiguous)
        #expect(links.first { $0.target == "Neexistuje" }?.resolution == .unresolved)
        let unresolved = try await index.unresolvedLinks()
        #expect(unresolved.contains { $0.link.target == "Neexistuje" })
        #expect(!unresolved.contains { $0.link.target == "Plan" })
        let withAmbiguous = try await index.unresolvedLinks(includeAmbiguous: true)
        #expect(withAmbiguous.contains { $0.link.target == "Plan" })
    }

    @Test func nearestNoteWinsFromASubfolder() async throws {
        let kolo = try #require(await index.note(atPath: "Projects/Kolo/Plan.md"))
        let service = try #require(await index.note(atPath: "Projects/Kolo/Servis kola.md"))
        let links = try await index.links(fromNote: service.id)
        let plan = links.first { $0.target == "Plan" }
        if let plan { #expect(plan.resolution == .note(kolo.id)) }
    }

    @Test func markdownLinksAreRelativeToTheNote() async throws {
        let note = try #require(await index.note(atPath: "format/Odkazy.md"))
        let links = try await index.links(fromNote: note.id).filter { $0.kind == .markdown }
        let kolo = try #require(await index.note(atPath: "Projects/Kolo/Plan.md"))
        let czech = try #require(await index.note(atPath: "Resources/Český název s diakritikou.md"))
        #expect(links.first { $0.target == "../Projects/Kolo/Plan.md" }?.resolution == .note(kolo.id))
        #expect(links.first { $0.target.hasPrefix("../Resources/Český") }?.resolution == .note(czech.id))
        #expect(links.first { $0.target == "../Projects/Kolo/Neexistuje.md" }?.resolution == .unresolved)
        #expect(!links.contains { $0.target.hasPrefix("https:") || $0.target.hasPrefix("mailto:") })
    }

    @Test func backlinks() async throws {
        let service = try #require(await index.note(atPath: "Projects/Kolo/Servis kola.md"))
        let backlinks = try await index.backlinks(to: service.id)
        #expect(backlinks.contains { $0.source.path == "format/Odkazy.md" })
        #expect(!backlinks.contains { $0.source.id == service.id })
        let czech = try #require(await index.note(atPath: "Resources/Český název s diakritikou.md"))
        #expect(try await index.backlinks(to: czech.id).contains { $0.source.path == "format/Odkazy.md" })
    }

    @Test func linkKeepsTargetWhenTheTargetIsRenamed() async throws {
        let service = try #require(await index.note(atPath: "Projects/Kolo/Servis kola.md"))
        try env.move("Projects/Kolo/Servis kola.md", "Projects/Kolo/Oprava kola.md")
        try await indexer.apply([.changed("Projects/Kolo/Servis kola.md"), .changed("Projects/Kolo/Oprava kola.md")])
        let moved = try #require(await index.note(atPath: "Projects/Kolo/Oprava kola.md"))
        #expect(moved.id == service.id)
        // `[[Servis kola]]` no longer resolves
        let odkazy = try #require(await index.note(atPath: "format/Odkazy.md"))
        let links = try await index.links(fromNote: odkazy.id)
        // (the alias `Servis kola` of Sport takes over)
        let sport = try #require(await index.note(atPath: "Areas/Sport.md"))
        #expect(links.first { $0.target == "Servis kola" }?.resolution == .note(sport.id))
        // and the note with that name wins again when it appears
        try env.write("Servis kola.md", "# Nový servis\n")
        try await indexer.apply([.changed("Servis kola.md")])
        let fresh = try #require(await index.note(atPath: "Servis kola.md"))
        let again = try await index.links(fromNote: odkazy.id)
        #expect(again.first { $0.target == "Servis kola" }?.resolution == .note(fresh.id))
    }

    // MARK: Tags, headings

    @Test func tagUsesGiveOneRowForANoteAndATag() async throws {
        let uses = try await index.tagUses()
        let counts = try await index.tags()
        for count in counts {
            let rows = uses.filter { $0.tag == count.tag }
            #expect(rows.count == count.noteCount)
            #expect(Set(rows.map(\.path)).count == rows.count)
        }
        #expect(uses.contains { $0.tag == "oblast/dilna" })
    }

    @Test func tags() async throws {
        let tags = try await index.tags()
        let keys = Set(tags.map(\.tag))
        #expect(keys.contains("kolo"))
        #expect(keys.contains("oblast/dilna"))
        #expect(keys.contains("zahrada"))
        #expect(!keys.contains("2026"))
        #expect(!keys.contains("neni-tag"))
        let notes = try await index.notes(taggedWith: "#Oblast")
        #expect(notes.contains { $0.path == "format/Tagy.md" })
        #expect(try await index.notes(taggedWith: "oblast", includeSubtags: false).isEmpty)
    }

    @Test func taggedNoteCountCountsEachNoteOnce() async throws {
        let paths = Set(try await index.tagUses().map(\.path))
        #expect(!paths.isEmpty)
        #expect(try await index.taggedNoteCount() == paths.count)
    }

    @Test func frontmatterTagsCount() async throws {
        let notes = try await index.notes(taggedWith: "servis")
        #expect(notes.contains { $0.path == "format/Frontmatter.md" })
    }

    @Test func headings() async throws {
        let note = try #require(await index.note(atPath: "format/Odkazy.md"))
        let headings = try await index.headings(ofNote: note.id)
        #expect(headings.first?.level == 1)
        #expect(headings.first?.text == "Odkazy všech typů")
        #expect(headings.contains { $0.text == "Nevyřešené" })
        // the heading in the code block is not one
        let tagy = try #require(await index.note(atPath: "format/Tagy.md"))
        #expect(try await index.headings(ofNote: tagy.id).allSatisfy { $0.text != "Nadpis" })
    }

    // MARK: Problems

    @Test func notesThatCannotBeReadAreReportedNotIndexed() async throws {
        try env.writeData("rozbite.md", Data([0x23, 0x20, 0xFF, 0xFE, 0x0A]))
        try env.symlink("odkaz.md", to: "Uvod.md")
        let report = try await indexer.sync()
        #expect(report.problems == 1)
        #expect(try await index.note(atPath: "rozbite.md") == nil)
        let issues = try await index.issues()
        #expect(issues.contains { $0.path == "rozbite.md" && $0.kind == .notUTF8 })
        #expect(issues.contains { $0.path == "odkaz.md" && $0.kind == .symbolicLink })
        // it is not read again while it does not change, and disappears with the file
        #expect(try await indexer.sync().problems == 0)
        try env.remove("rozbite.md")
        try await indexer.sync()
        #expect(try await index.issues().allSatisfy { $0.path != "rozbite.md" })
    }

    @Test func aNoteThatBecomesUnreadableLeavesTheIndex() async throws {
        let before = try await index.stats().notes
        try env.writeData("Uvod.md", Data([0xFF, 0xFF]))
        try await indexer.apply([.changed("Uvod.md")])
        #expect(try await index.note(atPath: "Uvod.md") == nil)
        #expect(try await index.stats().notes == before - 1)
        try env.write("Uvod.md", "# Uvod zpět\n")
        try await indexer.apply([.changed("Uvod.md")])
        #expect(try await index.note(atPath: "Uvod.md")?.title == "Uvod zpět")
        #expect(try await index.issues().allSatisfy { $0.path != "Uvod.md" })
    }

    @Test func invalidFrontmatterIsAnIssueNotAFailure() async throws {
        let issues = try await index.issues()
        #expect(issues.contains { $0.path == "format/Frontmatter neplatny.md" && $0.kind == .invalidFrontmatter })
        #expect(try await index.note(atPath: "format/Frontmatter neplatny.md") != nil)
    }
}

extension TestVault {
    func symlink(_ relative: String, to target: String) throws {
        try FileManager.default.createSymbolicLink(atPath: path(relative), withDestinationPath: target)
    }
}
