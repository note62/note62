import Foundation
import MarkdownKit
import Testing
import VaultKit

@testable import IndexKit

/// Resolving the target of a link in memory (docs/02, "Rozlišení cíle"): the table of cases, and the proof that
/// it is the same as what the index stores.
struct LinkResolutionTests {
    /// What a case expects: a note, a file, nothing, or an ambiguous link.
    enum Expected: Equatable, CustomStringConvertible {
        case note(String)
        case file(String)
        case unresolved
        case ambiguous

        var description: String {
            switch self {
            case .note(let path): return "note \(path)"
            case .file(let path): return "file \(path)"
            case .unresolved: return "unresolved"
            case .ambiguous: return "ambiguous"
            }
        }

        init(_ ref: LinkTargetRef) {
            switch ref {
            case .note(let path): self = .note(path)
            case .file(let path): self = .file(path)
            case .unresolved: self = .unresolved
            case .ambiguous: self = .ambiguous
            }
        }
    }

    struct Case: CustomTestStringConvertible {
        var link: String
        var from: String
        var expected: Expected
        var testDescription: String { "\(link) in \(from) -> \(expected)" }
    }

    static let snapshot = LinkSnapshot(
        notes: [
            .init(path: "Inbox.md", aliases: []),
            .init(path: "Projects/Alpha.md", aliases: ["Alfa", "Bobík"]),
            .init(path: "Projects/Sub/Deep.md", aliases: []),
            .init(path: "A/Todo.md", aliases: []),
            .init(path: "A/Sub/Item.md", aliases: []),
            .init(path: "B/Todo.md", aliases: []),
            .init(path: "Úkoly.md", aliases: []),
            .init(path: "Zahrada.md", aliases: []),
            .init(path: "Bobík.md", aliases: []),
            .init(path: "lower/note.md", aliases: []),
            .init(path: "upper/Note.md", aliases: []),
            .init(path: "Verze 1.2.md", aliases: []),
            .init(path: "Cesty/Špatná Složka/Poznámka.md", aliases: []),
        ],
        files: [
            "attachments/photo.png",
            "A/attachments/photo.png",
            "B/diagram.pdf",
            "Projects/Sub/scan.PDF",
            "Docs/flow.mermaid",
            "Docs/seq.plantuml",
            "tok.puml",
            "g.MMD",
        ])

    static let cases: [Case] = [
        // The name of a unique note, from anywhere, with and without a path.
        Case(link: "[[Alpha]]", from: "Inbox.md", expected: .note("Projects/Alpha.md")),
        Case(link: "[[Alpha]]", from: "A/Sub/Item.md", expected: .note("Projects/Alpha.md")),
        Case(link: "[[Projects/Alpha]]", from: "B/Todo.md", expected: .note("Projects/Alpha.md")),
        Case(link: "[[Alpha.md]]", from: "Inbox.md", expected: .note("Projects/Alpha.md")),
        Case(link: "[[Missing]]", from: "Inbox.md", expected: .unresolved),
        Case(link: "[[Other/Alpha]]", from: "Inbox.md", expected: .unresolved),
        // Fragments, aliases of the text and embeds of notes do not change the target.
        Case(link: "[[Alpha#Heading]]", from: "Inbox.md", expected: .note("Projects/Alpha.md")),
        Case(link: "[[Alpha#^block]]", from: "Inbox.md", expected: .note("Projects/Alpha.md")),
        Case(link: "[[Alpha|text]]", from: "Inbox.md", expected: .note("Projects/Alpha.md")),
        Case(link: "![[Alpha#Heading]]", from: "Inbox.md", expected: .note("Projects/Alpha.md")),
        // Letter case does not matter, but an exact match of it wins.
        Case(link: "[[ALPHA]]", from: "Inbox.md", expected: .note("Projects/Alpha.md")),
        Case(link: "[[projects/ALPHA]]", from: "Inbox.md", expected: .note("Projects/Alpha.md")),
        Case(link: "[[zahrada]]", from: "Inbox.md", expected: .note("Zahrada.md")),
        Case(link: "[[Note]]", from: "Inbox.md", expected: .note("upper/Note.md")),
        Case(link: "[[note]]", from: "Inbox.md", expected: .note("lower/note.md")),
        Case(link: "[[NOTE]]", from: "Inbox.md", expected: .ambiguous),
        // Unicode: composed and decomposed forms are one name, diacritics are part of the name.
        Case(link: "[[Úkoly]]", from: "Inbox.md", expected: .note("Úkoly.md")),
        Case(link: "[[U\u{301}koly]]", from: "Inbox.md", expected: .note("Úkoly.md")),
        Case(link: "[[úkoly]]", from: "Inbox.md", expected: .note("Úkoly.md")),
        Case(link: "[[Ukoly]]", from: "Inbox.md", expected: .unresolved),
        Case(link: "[Úkoly](U\u{301}koly.md)", from: "Inbox.md", expected: .note("Úkoly.md")),
        Case(link: "[x](%C3%9Akoly.md)", from: "A/Todo.md", expected: .unresolved),
        Case(link: "[x](../%C3%9Akoly.md)", from: "A/Todo.md", expected: .note("Úkoly.md")),
        Case(
            link: "[[Cesty/Špatná Složka/Poznámka]]", from: "Inbox.md",
            expected: .note("Cesty/Špatná Složka/Poznámka.md")),
        Case(link: "[[Složka/Poznámka]]", from: "Inbox.md", expected: .unresolved),
        // A dot in a name is not an extension.
        Case(link: "[[Verze 1.2]]", from: "Inbox.md", expected: .note("Verze 1.2.md")),
        // The same name in several folders: the nearest note, a tie is ambiguous.
        Case(link: "[[Todo]]", from: "A/Sub/Item.md", expected: .note("A/Todo.md")),
        Case(link: "[[Todo]]", from: "A/Other.md", expected: .note("A/Todo.md")),
        Case(link: "[[Todo]]", from: "B/Other.md", expected: .note("B/Todo.md")),
        Case(link: "[[Todo]]", from: "Inbox.md", expected: .ambiguous),
        Case(link: "[[Todo]]", from: "Projects/Alpha.md", expected: .ambiguous),
        Case(link: "[[A/Todo]]", from: "Inbox.md", expected: .note("A/Todo.md")),
        Case(link: "[[B/Todo]]", from: "A/Sub/Item.md", expected: .note("B/Todo.md")),
        // The unique name comes before an alias; with no such name the alias is used.
        Case(link: "[[Bobík]]", from: "Inbox.md", expected: .note("Bobík.md")),
        Case(link: "[[bobík]]", from: "A/Todo.md", expected: .note("Bobík.md")),
        Case(link: "[[Alfa]]", from: "Inbox.md", expected: .note("Projects/Alpha.md")),
        Case(link: "[[ALFA]]", from: "B/Todo.md", expected: .note("Projects/Alpha.md")),
        // A relative wikilink is relative to the note, one without dots from the root of the vault.
        Case(link: "[[../Inbox]]", from: "A/Todo.md", expected: .note("Inbox.md")),
        Case(link: "[[./Todo]]", from: "A/Other.md", expected: .note("A/Todo.md")),
        Case(link: "[[../Todo]]", from: "A/Sub/Item.md", expected: .note("A/Todo.md")),
        Case(link: "[[../../Inbox]]", from: "A/Todo.md", expected: .unresolved),
        // Markdown links are paths relative to the note.
        Case(link: "[t](../Inbox.md)", from: "A/Todo.md", expected: .note("Inbox.md")),
        Case(link: "[t](Todo.md)", from: "A/Sub/Item.md", expected: .unresolved),
        Case(link: "[t](../Todo.md#Heading)", from: "A/Sub/Item.md", expected: .note("A/Todo.md")),
        Case(link: "[t](Todo.md)", from: "B/Other.md", expected: .note("B/Todo.md")),
        Case(link: "[t](/B/Todo.md)", from: "A/Todo.md", expected: .note("B/Todo.md")),
        Case(link: "[t](../../Inbox.md)", from: "A/Todo.md", expected: .unresolved),
        // Attachments: by name, nearest, by path.
        Case(link: "![[photo.png]]", from: "A/Todo.md", expected: .file("A/attachments/photo.png")),
        Case(link: "![[photo.png]]", from: "B/Todo.md", expected: .file("attachments/photo.png")),
        Case(link: "![[photo.png]]", from: "Inbox.md", expected: .file("attachments/photo.png")),
        Case(link: "![[PHOTO.PNG]]", from: "Inbox.md", expected: .file("attachments/photo.png")),
        Case(link: "![[A/attachments/photo.png]]", from: "Inbox.md", expected: .file("A/attachments/photo.png")),
        Case(link: "![](attachments/photo.png)", from: "Inbox.md", expected: .file("attachments/photo.png")),
        Case(link: "![](../attachments/photo.png)", from: "A/Todo.md", expected: .file("attachments/photo.png")),
        Case(link: "![](attachments/photo.png)", from: "A/Todo.md", expected: .file("A/attachments/photo.png")),
        Case(link: "![[diagram.pdf#page=2]]", from: "Inbox.md", expected: .file("B/diagram.pdf")),
        Case(link: "[scan](Sub/scan.pdf)", from: "Projects/Alpha.md", expected: .file("Projects/Sub/scan.PDF")),
        Case(link: "![[missing.png]]", from: "Inbox.md", expected: .unresolved),
        // Diagram sources are files, also the extensions that are longer than six letters.
        Case(link: "![[flow.mermaid]]", from: "Inbox.md", expected: .file("Docs/flow.mermaid")),
        Case(link: "[[seq.plantuml]]", from: "A/Todo.md", expected: .file("Docs/seq.plantuml")),
        Case(link: "![[tok.puml]]", from: "Inbox.md", expected: .file("tok.puml")),
        Case(link: "[[Docs/flow.mermaid]]", from: "Inbox.md", expected: .file("Docs/flow.mermaid")),
        Case(link: "![[G.mmd]]", from: "Inbox.md", expected: .file("g.MMD")),
        Case(link: "![[missing.mermaid]]", from: "Inbox.md", expected: .unresolved),
        // A heading of the same note has no target to resolve.
        Case(link: "https://example.com is not a link of the vault", from: "Inbox.md", expected: .unresolved),
    ]

    @Test(arguments: cases)
    func resolvesLikeDocs(_ test: Case) {
        let document = MarkdownDocument(test.link)
        let parsed = document.links.compactMap(ParsedLink.init(_:))
        if test.expected == .unresolved, parsed.isEmpty { return }  // no link of the vault at all
        guard let link = parsed.first else {
            Issue.record("No link found in \(test.link)")
            return
        }
        #expect(Expected(Self.snapshot.resolve(link, from: test.from)) == test.expected)
    }

    // MARK: The same as the index

    /// Every link of a vault resolves in memory exactly as the index stored it.
    @Test func inMemoryResolutionEqualsTheIndex() async throws {
        let env = try TestVault()
        let notes: [String: String] = [
            "Inbox.md":
                "[[Alpha]] [[Todo]] [[Alfa]] [[A/Todo]] [[ALPHA#H]] [[Missing]] [t](A/Todo.md) ![[photo.png]]\n",
            "Projects/Alpha.md":
                "---\naliases: [Alfa, Bobík]\n---\n[[Todo]] [[bobík]] [[../Inbox]] [x](../Inbox.md) ![](../attachments/photo.png)\n",
            "A/Todo.md": "[[Todo]] [[Alpha]] ![[photo.png]] ![](attachments/photo.png) [[Sub/Item]] [[Úkoly]]\n",
            "A/Sub/Item.md": "[[Todo]] [[B/Todo]] [[../Todo]] [t](../Todo.md) ![[photo.png]]\n",
            "B/Todo.md": "[[Todo]] [[Bobík]] ![[photo.png]] [[Alfa]]\n",
            "Bobík.md": "[[Alfa]] [[Alpha]]\n",
            "Úkoly.md": "[[U\u{301}koly]] [[ukoly]] [[úkoly#x]]\n",
            "lower/note.md": "[[Note]] [[note]] [[NOTE]]\n",
            "upper/Note.md": "[[Note]] [[note]]\n",
        ]
        for (path, text) in notes { try env.write(path, text) }
        try env.writeData("attachments/photo.png", Data([1]))
        try env.writeData("A/attachments/photo.png", Data([2]))
        let index = try env.openIndex()
        try await VaultIndexer(vault: env.vault, index: index).sync()
        let snapshot = try await index.linkSnapshot()

        var compared = 0
        for note in try await index.notes() {
            let stored = try await index.links(fromNote: note.id)
            let text = try env.vault.readNote(at: note.path)
            let parsed = MarkdownDocument(text).links.compactMap(ParsedLink.init(_:))
            #expect(parsed.count == stored.count, "\(note.path)")
            for (link, indexed) in zip(parsed, stored) {
                let memory = snapshot.resolve(link, from: note.path)
                let expected: LinkTargetRef
                switch indexed.resolution {
                case .note(let id): expected = .note(try await index.note(id: id)?.path ?? "?")
                case .attachment(let path): expected = .file(path)
                case .unresolved: expected = .unresolved
                case .ambiguous: expected = .ambiguous
                }
                if link.target.isEmpty { continue }
                #expect(memory == expected, "\(note.path): \(link.target) -> \(memory) vs \(expected)")
                compared += 1
            }
        }
        #expect(compared > 30)
    }
}
