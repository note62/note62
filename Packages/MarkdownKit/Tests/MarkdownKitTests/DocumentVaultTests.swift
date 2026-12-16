import Foundation
import Testing

@testable import MarkdownKit

private let vaultRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("Fixtures/SampleVault")

private func document(_ name: String) throws -> MarkdownDocument {
    // Foundation drops a BOM when it decodes a file; the application keeps it, so put it back.
    let bytes = try Data(contentsOf: vaultRoot.appendingPathComponent(name))
    var text = String(bytes: bytes, encoding: .utf8) ?? ""
    if bytes.starts(with: [0xEF, 0xBB, 0xBF]), !text.hasPrefix("\u{FEFF}") { text = "\u{FEFF}" + text }
    return MarkdownDocument(text)
}

@Test func sampleLinks() throws {
    let note = try document("format/Odkazy.md")
    let wiki = note.links.filter { $0.kind == .wikilink }
    #expect(wiki.count == 28)
    func find(_ target: String, heading: String? = nil, block: String? = nil, text: String? = nil) -> Bool {
        wiki.contains { $0.target == target && $0.heading == heading && $0.blockID == block && $0.text == text }
    }
    #expect(find("Servis kola") && find("Servis kola", text: "oprava kola"))
    #expect(find("Servis kola", heading: "Výměna řetězu") && find("Servis kola", block: "zaruka"))
    #expect(
        find("Projects/Kolo/Plan") && find("Projects/Zahrada/Plan") && find("Projects/Kolo/Plan", text: "plán kola"))
    #expect(find("Verze 1.2 návrhu") && find("Servis kola.md") && find("servis kola"))
    #expect(find("", heading: "Wiki odkazy (vyřešené)") && find("", block: "odstavec") && find("", text: "jen text"))
    #expect(wiki.filter { $0.target == "Servis kola" && $0.text == "text" }.count == 1)
    #expect(note.links.filter { $0.kind == .embed }.map(\.target) == ["chybi-2026-01-01-0000.png"])
    let markdown = note.links.filter { $0.kind == .markdown }
    #expect(markdown.count == 8 && markdown.filter(\.isExternal).count == 2)
    #expect(markdown.contains { $0.target == "../Resources/Český název s diakritikou.md" })
    #expect(markdown.contains { $0.target == "../Projects/Kolo/Servis kola.md" && $0.heading == "Výměna-řetězu" })
    // Nothing in the section "Nejsou odkazy": inline code, an escaped link and the code block.
    for link in note.links {
        let line = note.lineText(link.location.line)
        #expect(!line.contains("V inline kódu") && !line.contains("Escapované"))
    }
    let code = try #require(note.codeBlocks.first)
    #expect(!note.links.contains { code.location.lines.contains($0.location.line) })
    #expect(note.blockIDs.map(\.id) == ["odstavec"])
}

@Test func sampleEmbeds() throws {
    let note = try document("format/Embedy.md")
    let embeds = note.links.filter { $0.kind == .embed }
    #expect(embeds.count == 17)
    #expect(embeds.filter { $0.width == 300 }.count == 1 && embeds.filter { $0.width == 120 }.count == 1)
    #expect(embeds.filter { $0.target.hasSuffix(".pdf") }.map(\.page) == [nil, 1, 3])
    #expect(
        embeds.filter { $0.targetKind == .note }.map(\.target) == [
            "Servis kola", "Servis kola", "Transkluze A", "Transkluze hloubka 1", "Neexistuje", "Neexistuje",
        ])
    #expect(embeds.first { $0.target == "Servis kola" && $0.heading != nil }?.heading == "Výměna řetězu")
    #expect(note.links.filter { $0.kind == .image }.map(\.text) == ["Alt text"])
    #expect(embeds.contains { $0.targetKind == .other })
}

@Test func sampleCallouts() throws {
    let note = try document("format/Callouty.md")
    #expect(note.callouts.count == 37)
    let types = note.callouts.map(\.type)
    for type in [
        "note", "info", "tip", "success", "question", "warning", "danger", "bug", "example", "quote", "you", "agent",
    ] {
        #expect(types.contains(type), "\(type)")
    }
    let hint = try #require(note.callouts.first { $0.type == "hint" })
    #expect(hint.canonicalType == "tip" && hint.isKnownType)
    let unknown = try #require(note.callouts.first { $0.type == "neznamy" })
    #expect(unknown.canonicalType == "note" && !unknown.isKnownType && unknown.title == "Neznámý typ")
    #expect(
        note.callouts.filter { $0.fold == .collapsed }.count == 3
            && note.callouts.filter { $0.fold == .expanded }.count == 1)
    #expect(note.callouts.first { $0.type == "WARNING" }?.canonicalType == "warning")
    // Own names, attributes: the section "Ikony, barva a vlastní název".
    let own = try #require(note.callouts.first { $0.type == "Něco" && $0.fold == .collapsed })
    #expect(own.canonicalType == "note" && !own.isKnownType && own.color == "red" && own.icon == "home")
    #expect(own.fold == .collapsed && own.title == "Sbalený s vlastním nadpisem")
    let spaced = try #require(note.callouts.first { $0.type == "Trhni si" })
    #expect(spaced.color == "blue" && spaced.icon == nil && !spaced.hasAttributes)
    let ignored = try #require(note.callouts.first { $0.type == "note" && $0.hasAttributes })
    #expect(ignored.color == "red" && ignored.icon == nil)
    #expect(note.callouts.first { $0.type == "agent" }?.icon == "bot")
    // The callout with formatting has a link and a task inside; nested callouts overlap.
    let rich = try #require(note.callouts.first { $0.title.hasPrefix("Callout s") })
    #expect(note.links.contains { rich.location.lines.contains($0.location.line) })
    #expect(note.taskLines.contains { rich.location.lines.contains($0.location.line) })
    let outer = try #require(note.callouts.first { $0.title == "Vnější" })
    let inner = try #require(note.callouts.first { $0.title == "Vnořený" })
    #expect(
        outer.location.lines.contains(inner.location.line)
            && inner.location.lines.upperBound == outer.location.lines.upperBound)
}

@Test func sampleFrontmatter() throws {
    let full = try #require(try document("format/Frontmatter.md").frontmatter)
    #expect(full.error == nil)
    #expect(full.title == "Plný frontmatter (přepsaný název)")
    #expect(full.tags == ["kolo", "servis", "oblast/dilna"])
    #expect(full.aliases == ["Note 62 ukázka", "Alias: s dvojtečkou"] && full.cssClasses == ["siroka", "ukazka"])
    #expect(full["priority"] == .integer(2) && full["status"] == .string("active"))
    let seznam: FrontmatterValue = .list([.string("jedna"), .string("dva")])
    let custom: [String: FrontmatterValue] = ["vnorene": .string("hodnota"), "seznam": seznam]
    #expect(full["vlastni"] == FrontmatterValue.map(custom))
    if case .date(_, let source)? = full["created"] { #expect(source == "2026-11-02") } else { Issue.record("created") }
    #expect(
        full.entries.map(\.key) == [
            "type", "status", "title", "tags", "aliases", "cssclasses", "created", "priority", "vlastni",
        ])

    let minimal = try #require(try document("format/Frontmatter minimalni.md").frontmatter)
    #expect(minimal.tags == ["kolo"] && minimal.error == nil)

    let invalid = try document("format/Frontmatter neplatny.md")
    let error = try #require(invalid.frontmatter?.error)
    #expect(error.line == 2 && invalid.frontmatter?.entries.isEmpty == true)
    #expect(invalid.links.map(\.target) == ["Odkazy"] && invalid.tags.map(\.name) == ["tag-z-tela"])

    #expect(try document("format/Bez frontmatteru.md").frontmatter == nil)
    #expect(try document("format/Prazdna.md").lineCount == 0)
}

@Test func sampleBOMAndLineEndings() throws {
    for name in ["format/BOM.md", "format/CRLF.md"] {
        let note = try document(name)
        let frontmatter = try #require(note.frontmatter, "\(name)")
        #expect(frontmatter.error == nil && !frontmatter.entries.isEmpty, "\(name)")
        #expect(!note.headings.isEmpty, "\(name)")
    }
    let bom = try document("format/BOM.md")
    #expect(bom.text.hasPrefix("\u{FEFF}") && bom.frontmatter?.location.range.lowerBound == 0)
    let crlf = try document("format/CRLF.md")
    #expect(crlf.text.contains("\r\n") && crlf.lineText(0) == "---")
}

@Test func sampleTagsHeadingsAndBlocks() throws {
    let tags = try document("format/Tagy.md").tags.map(\.name)
    for expected in [
        "kolo", "servis-kola", "servis_kola", "q4", "oblast/dilna/naradi", "údržba", "Zahrada", "face", "konec-vety",
    ] {
        #expect(tags.contains(expected), "\(expected)")
    }
    for unexpected in ["2026", "1abc", "neni-tag", "skryty", "ff0000", "1f6feb", "sekce", "kotva", "Platné"] {
        #expect(!tags.contains(unexpected), "\(unexpected)")
    }
    let extra = try document("format/Dalsi prvky.md")
    #expect(extra.codeBlocks.map(\.kind) == [.mermaid, .mermaid, .mermaid, .plantuml, .other, .other, .other])
    #expect(extra.codeBlocks[0].content.hasPrefix("flowchart LR"))
    #expect(extra.comments.count == 2 && extra.comments[1].text.contains("[[Odkazy]]"))
    #expect(extra.comments[1].location.lines.count == 4)
    #expect(
        !extra.links.contains {
            $0.target == "Odkazy" && $0.location.line == extra.comments[1].location.lines.lowerBound + 2
        })
    #expect(!extra.tags.contains { $0.name == "skrytytag" })
    #expect(extra.blockIDs.map(\.id) == ["shrnuti"])
    let headings = try document("Uvod.md").headings
    #expect(headings.first?.level == 1)
}

@Test func sampleTaskNotes() throws {
    let tasks = try document("tasks/Okrajove pripady.md")
    #expect(tasks.taskLines.count > 10)
    for line in tasks.taskLines {
        #expect(tasks.substring(line.checkboxRange).count == 3)
        #expect(tasks.lineRange(line.location.line).contains(line.checkboxRange.lowerBound))
    }
    // Code blocks and comments of the notes with tasks hide their lines.
    let code = tasks.codeBlocks.flatMap { $0.location.lines }
    #expect(!tasks.taskLines.contains { code.contains($0.location.line) })
    let views = try document("tasks/Pohledy.md")
    #expect(views.codeBlocks.contains { $0.kind == .tasks })
}
