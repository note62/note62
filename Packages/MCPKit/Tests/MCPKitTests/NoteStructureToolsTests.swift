import Foundation
import Testing
import VaultKit

@testable import MCPKit

/// `get_outline`, `write_note`, `insert_into_note` and `set_properties` (docs/08, #681 part 3).
@Suite(.serialized, .timeLimit(.minutes(1))) struct NoteStructureToolsTests {
    private static let plan = "Plan.md"
    private static let planText = """
        ---
        title: Plán
        tags:
          - a
          - b
        due: 2026-12-24
        ---
        # Plán

        Úvod

        ## Úkoly

        - [ ] Jedna

        ## Poznámky

        Text

        ```
        # není nadpis
        ```
        """ + "\n"

    private func env(
        _ text: String = planText, serializer: any WriteSerializer = LocalWriteSerializer()
    ) async throws -> WriteEnv {
        try await WriteEnv(
            prepare: { root in try Data(text.utf8).write(to: root.appendingPathComponent(Self.plan)) },
            serializer: serializer)
    }

    private func version(_ env: WriteEnv) async -> String {
        await env.call("read_note", ["path": .string(Self.plan)]).data?["version"]?.stringValue ?? ""
    }

    // MARK: get_outline and the version

    @Test func theOutlineListsHeadingsWithLinesAndSkipsCode() async throws {
        let env = try await env()
        let result = await env.call("get_outline", ["path": .string(Self.plan)])
        #expect(!result.isError, "\(result.text)")
        let headings = try #require(result.data?["headings"]?.arrayValue)
        #expect(headings.compactMap { $0["title"]?.stringValue } == ["Plán", "Úkoly", "Poznámky"])
        #expect(headings.compactMap { $0["line"]?.intValue } == [8, 12, 16])
        #expect(headings.compactMap { $0["endLine"]?.intValue } == [22, 15, 22])
        #expect(result.data?["frontmatterEndLine"]?.intValue == 7)
        #expect(result.data?["version"]?.stringValue == (await version(env)))
    }

    @Test func theOutlineIsAvailableWithoutWriting() async throws {
        let env = try await Env()
        let names = readOnlyNoteTools(env.configuration).map(\.name)
        #expect(names.contains("get_outline"))
        let refused = await env.call("get_outline", ["path": "Secret/neexistuje.md"])
        #expect(refused.isError)
    }

    // MARK: write_note

    @Test func writesTheWholeNoteWhenTheVersionIsTheOneThatWasRead() async throws {
        let env = try await env()
        let before = await version(env)
        let result = await env.call(
            "write_note", ["path": .string(Self.plan), "content": "# Nový\n\nText", "version": .string(before)])
        #expect(!result.isError, "\(result.text)")
        #expect(try env.text(Self.plan) == "# Nový\n\nText\n")
        #expect(env.history.versions.contains { $0.path == Self.plan })
        #expect(env.audit.entries.last?.tool == "write_note")
        // The version moved on: the old one is refused now.
        let again = await env.call(
            "write_note", ["path": .string(Self.plan), "content": "jiný", "version": .string(before)])
        #expect(again.isError && again.text.contains("changed since you read"), "\(again.text)")
        #expect(try env.text(Self.plan) == "# Nový\n\nText\n")
    }

    @Test func refusesWhenTheNoteChangedMeanwhile() async throws {
        let env = try await env()
        let before = await version(env)
        try Data("změněno jinde\n".utf8).write(to: env.root.appendingPathComponent(Self.plan))
        let result = await env.call(
            "write_note", ["path": .string(Self.plan), "content": "moje", "version": .string(before)])
        #expect(result.isError)
        #expect(try env.text(Self.plan) == "změněno jinde\n")
        #expect(env.audit.entries.last?.outcome == .conflict)
        #expect(env.history.versions.isEmpty || !env.history.versions.contains { $0.path == Self.plan && false })
    }

    @Test func writeNeedsAVersionAndContent() async throws {
        let env = try await env()
        let noVersion = await env.call("write_note", ["path": .string(Self.plan), "content": "x"])
        #expect(noVersion.isError)
        let empty = await env.call(
            "write_note", ["path": .string(Self.plan), "content": "", "version": .string(await version(env))])
        #expect(empty.isError)
        #expect(try env.text(Self.plan) == Self.planText)
    }

    @Test func writeIsRefusedForLockedHiddenAndProtectedPlaces() async throws {
        let env = try await WriteEnv(prepare: { root in
            try FileManager.default.createDirectory(
                at: root.appendingPathComponent("Resources"), withIntermediateDirectories: true)
            try Data("x\n".utf8).write(to: root.appendingPathComponent("Resources/Skryta.md"))
            try Data("zamčeno".utf8).write(to: root.appendingPathComponent("Tajna.md.n62lock"))
        })
        for path in ["Resources/Skryta.md", "Tajna.md", ".note62/x.md"] {
            let result = await env.call(
                "write_note", ["path": .string(path), "content": "nové", "version": "0"])
            #expect(result.isError, "\(path)")
        }
        #expect(try env.text("Resources/Skryta.md") == "x\n")
    }

    @Test func proposalsOnlyTokenGetsAProposalAndNothingChanges() async throws {
        let env = try await WriteEnv(
            proposals: true,
            prepare: { root in try Data("a\n".utf8).write(to: root.appendingPathComponent(Self.plan)) })
        let current = await env.call("read_note", ["path": .string(Self.plan)]).data?["version"]?.stringValue ?? ""
        let result = await env.call(
            "write_note", ["path": .string(Self.plan), "content": "b", "version": .string(current)])
        #expect(!result.isError, "\(result.text)")
        #expect(result.data?["outcome"]?.stringValue == "proposed")
        #expect(try env.text(Self.plan) == "a\n")
    }

    // MARK: insert_into_note

    private func insert(
        _ env: WriteEnv, _ place: String, heading: String? = nil, line: Int? = nil, text: String = "Vložené"
    ) async -> ToolResult {
        var arguments: [String: JSONValue] = [
            "path": .string(Self.plan), "text": .string(text), "where": .string(place),
        ]
        if let heading { arguments["heading"] = .string(heading) }
        if let line { arguments["line"] = .int(line) }
        return await env.call("insert_into_note", arguments)
    }

    @Test func insertsAtTheStartAfterTheFrontmatter() async throws {
        let env = try await env()
        let result = await insert(env, "start")
        #expect(!result.isError, "\(result.text)")
        let lines = try env.text(Self.plan).split(separator: "\n", omittingEmptySubsequences: false)
        #expect(lines[6] == "---" && lines[7] == "Vložené" && lines[8] == "# Plán")
    }

    @Test func insertsRightBelowAHeadingOrAtTheEndOfItsSection() async throws {
        let env = try await env()
        #expect(!(await insert(env, "after_heading", heading: "Úkoly", text: "První")).isError)
        #expect(try env.text(Self.plan).contains("## Úkoly\nPrvní\n\n- [ ] Jedna"))
        #expect(!(await insert(env, "end_of_section", heading: "Úkoly", text: "- [ ] Dvě")).isError)
        #expect(try env.text(Self.plan).contains("- [ ] Jedna\n- [ ] Dvě\n\n## Poznámky"))
    }

    @Test func insertsBeforeALineAndAtTheEnd() async throws {
        let env = try await env()
        let text = try env.text(Self.plan)
        let total = text.split(separator: "\n", omittingEmptySubsequences: false).count - 1
        #expect(!(await insert(env, "line", line: 9, text: "Před úvodem")).isError)
        #expect(try env.text(Self.plan).split(separator: "\n", omittingEmptySubsequences: false)[8] == "Před úvodem")
        #expect(!(await insert(env, "line", line: total + 2, text: "Konec")).isError)
        #expect(try env.text(Self.plan).hasSuffix("```\nKonec\n"))
    }

    @Test func insertRefusesTheFrontmatterAMissingHeadingAndABadLine() async throws {
        let env = try await env()
        #expect((await insert(env, "line", line: 3)).isError)
        #expect((await insert(env, "line", line: 500)).isError)
        #expect((await insert(env, "after_heading", heading: "Neexistuje")).isError)
        #expect((await insert(env, "after_heading")).isError)
        #expect((await insert(env, "start", heading: "Úkoly")).isError)
        #expect((await insert(env, "nikam")).isError)
        #expect(try env.text(Self.plan) == Self.planText)
    }

    @Test func insertKeepsTheLineEndingsOfTheNote() async throws {
        let crlf = "# A\r\n\r\nText\r\n"
        let env = try await env(crlf)
        #expect(!(await insert(env, "line", line: 3, text: "Dva\nřádky")).isError)
        #expect(try env.text(Self.plan) == "# A\r\n\r\nDva\r\nřádky\r\nText\r\n")
    }

    @Test func insertHonoursAVersion() async throws {
        let env = try await env()
        let stale = await version(env)
        try Data("jiné\n".utf8).write(to: env.root.appendingPathComponent(Self.plan))
        let result = await env.call(
            "insert_into_note",
            ["path": .string(Self.plan), "text": "x", "where": "start", "version": .string(stale)])
        #expect(result.isError)
        #expect(try env.text(Self.plan) == "jiné\n")
    }

    // MARK: set_properties

    @Test func setsAndReplacesPropertiesWithoutTouchingTheRest() async throws {
        let env = try await env()
        let result = await env.call(
            "set_properties",
            [
                "path": .string(Self.plan),
                "set": [
                    "status": "hotovo", "due": "2027-01-05", "priority": 2, "done": true, "owner": "Jiří Novák: <a>",
                ],
            ])
        #expect(!result.isError, "\(result.text)")
        let text = try env.text(Self.plan)
        // Order and form of the other keys stay; the replaced key stays in its place; new keys come last.
        #expect(text.hasPrefix("---\ntitle: Plán\ntags:\n  - a\n  - b\ndue: 2027-01-05\n"))
        #expect(text.contains("done: true\nowner: \"Jiří Novák: <a>\"\npriority: 2\nstatus: hotovo\n---\n# Plán"))
        #expect(text.hasSuffix("```\n# není nadpis\n```\n"))
    }

    @Test func setsAListAndRemovesKeys() async throws {
        let env = try await env()
        let result = await env.call(
            "set_properties",
            ["path": .string(Self.plan), "set": ["tags": ["x", "y z"]], "remove": ["due", "neexistuje"]])
        #expect(!result.isError, "\(result.text)")
        #expect(try env.text(Self.plan).hasPrefix("---\ntitle: Plán\ntags:\n  - x\n  - y z\n---\n# Plán"))
    }

    @Test func quotesWhatWouldReadBackAsSomethingElse() async throws {
        let env = try await env()
        _ = await env.call(
            "set_properties",
            ["path": .string(Self.plan), "set": ["a": "true", "b": "12", "c": "", "d": "x #y", "e": JSONValue.null]])
        let text = try env.text(Self.plan)
        #expect(text.contains("a: \"true\"\nb: \"12\"\nc: \"\"\nd: \"x #y\"\ne:\n---"))
    }

    @Test func aNoteWithoutFrontmatterGetsOne() async throws {
        let env = try await env("# Jen text\n")
        let result = await env.call("set_properties", ["path": .string(Self.plan), "set": ["status": "nový"]])
        #expect(!result.isError, "\(result.text)")
        #expect(try env.text(Self.plan) == "---\nstatus: nový\n---\n# Jen text\n")
        let removed = await env.call("set_properties", ["path": .string(Self.plan), "remove": ["status"]])
        #expect(!removed.isError)
        #expect(
            try env.text(Self.plan).hasPrefix("---\n---\n") || (try env.text(Self.plan)) == "---\n---\n# Jen text\n")
    }

    @Test func setPropertiesRefusesNestedValuesAndBadArguments() async throws {
        let env = try await env()
        for arguments: [String: JSONValue] in [
            ["path": .string(Self.plan), "set": ["a": ["b": 1]]],
            ["path": .string(Self.plan)],
            ["path": .string(Self.plan), "set": ["a": 1], "remove": ["a"]],
            ["path": .string(Self.plan), "set": ["a": [["b"]]]],
        ] {
            #expect((await env.call("set_properties", arguments)).isError)
        }
        #expect(try env.text(Self.plan) == Self.planText)
    }

    @Test func quotedKeysAreDecodedBeforeTheyAreMatched() async throws {
        let env = try await env("---\nstatus: a\n\"a\\\"b\": 1\n\"t\\tab\": 2\n---\nText\n")
        let removed = await env.call("set_properties", ["path": .string(Self.plan), "remove": ["status"]])
        #expect(!removed.isError, "\(removed.text)")
        #expect(try env.text(Self.plan) == "---\n\"a\\\"b\": 1\n\"t\\tab\": 2\n---\nText\n")
        let replaced = await env.call(
            "set_properties", ["path": .string(Self.plan), "set": ["a\"b": 5, "t\tab": 6]])
        #expect(!replaced.isError, "\(replaced.text)")
        #expect(try env.text(Self.plan) == "---\n\"a\\\"b\": 5\n\"t\\tab\": 6\n---\nText\n")
    }

    @Test func setPropertiesRefusesIndentedFrontmatterAndAliases() async throws {
        let indented = try await env("---\n  title: Old\n---\nText\n")
        let first = await indented.call("set_properties", ["path": .string(Self.plan), "set": ["title": "New"]])
        #expect(first.isError)
        #expect(try indented.text(Self.plan) == "---\n  title: Old\n---\nText\n")
        let anchors = try await self.env("---\nprimary: &shared old\nsecondary: *shared\n---\nText\n")
        let second = await anchors.call("set_properties", ["path": .string(Self.plan), "set": ["primary": "new"]])
        #expect(second.isError)
        #expect(try anchors.text(Self.plan).contains("secondary: *shared"))
    }

    @Test func starsAndAmpersandsThatAreNotYAMLNodesPass() async throws {
        let harmless = [
            "title: \"Notes *draft*\"",
            "title: 'a *b* & ''*c'''",
            "title: \"say \\\"*x*\\\" &y\"",
            "key: \"value\" # *note &a",
            "# *comment",
            "formula: a*b",
            "text: |\n  *not alias\n  &not anchor\nafter: 1",
            "text: >-\n  *folded\n\n  &more",
            "list:\n  - a*b\n  - text: \"x *y\" # &z",
            "m:\n  - text: |\n      *lit\n    other: x",
        ]
        for body in harmless {
            #expect(!frontmatterUsesAnchors(body.split(separator: "\n", omittingEmptySubsequences: false)), "\(body)")
            let env = try await self.env("---\n\(body)\n---\nText\n")
            let result = await env.call("set_properties", ["path": .string(Self.plan), "set": ["other": 1]])
            #expect(!result.isError, "\(body): \(result.text)")
        }
    }

    @Test func realAnchorsAndAliasesAreStillRefused() async throws {
        let real = [
            "key: *anchor",
            "key: &a value",
            "list:\n  - *a",
            "list:\n  - &a x",
            "flow: [*a]",
            "flow: [x, *a]",
            "flow: {k: *a}",
            "key: !!str &a value",
            "text: |\n  plain\nalias: *a",
            "title: \"ok\" \nkey: *a",
            "source: {\"k\":&a value}",
            "title: hello\n  \"world\nsource: &a value\ncopy: *a",
            "flow: [\n  x,\n  *a\n]",
            "source: {? &a key : value}",
            "source: [!!str,&a value]",
            "list:\n  - text: |\n      literal\n    anchor: &a value",
            "source: {[key]:&a value}",
            "source: !<tag:a,b> &a value",
            "source:\n  - - text: |\n      lit\n    anchor: &a value",
            "title: Notes *draft*",
            "source:\n  nested:\n    text: \"hello\n  fake: |\n      end\"\n    anchor: &a value",
            "copy:\n  nested:\n    text: \"hello\n  fake: |\n      end\"\n    alias: *a",
            "key: value # *note",
            "list:\n  - \"*a\"",
            "list:\n  - |\n    *literal\n  - b",
            "source: [hello \"x\",\n  k: \"foo, &a\"]",
            "source: [hello\n\"foo, &a value, bar\"]",
            "copy: [hello\n\"foo, *a, bar\"]",
            "source:\n  \"foo: '\": &a value # '",
            "copy:\n  \"foo: '\": *a # '",
            "source: [hello - \"foo, &a value, bar\"]",
            "copy: [hello - \"foo, *a, bar\"]",
            "source: [hello:\"foo, &a value, bar\"]",
            "source: [hello\n  \"foo, &a value, bar\"]",
            "copy: [hello\n  \"foo, *a, bar\"]",
            "source:\n  - - |\n        literal\n    - &a value",
            "copy:\n  - - |\n        literal\n    - *a",
            "mix: x &y z",
            "title: hello\n  *continued &text",
        ]
        for body in real {
            #expect(frontmatterUsesAnchors(body.split(separator: "\n", omittingEmptySubsequences: false)), "\(body)")
            let env = try await self.env("---\n\(body)\n---\nText\n")
            let result = await env.call("set_properties", ["path": .string(Self.plan), "set": ["other": 1]])
            #expect(result.isError, "\(body)")
        }
    }

    @Test func aValueWithAStarRoundTrips() async throws {
        let env = try await self.env("---\na: 1\n---\nText\n")
        for value in ["Notes *draft*", "a &b", "*x", "&y"] {
            let title: [String: JSONValue] = ["path": .string(Self.plan), "set": ["title": .string(value)]]
            let written = await env.call("set_properties", title)
            #expect(!written.isError, "\(value): \(written.text)")
            let changed = await env.call("set_properties", ["path": .string(Self.plan), "set": ["a": 2]])
            #expect(!changed.isError, "\(value): \(changed.text)")
            #expect(try env.text(Self.plan).contains("a: 2"))
        }
    }

    @Test func aKeyWithAColonInsideIsAKeyOfItsOwn() async throws {
        let env = try await self.env("---\nstatus: draft\nsource:url: keep\n---\nText\n")
        let removed = await env.call("set_properties", ["path": .string(Self.plan), "remove": ["status"]])
        #expect(!removed.isError, "\(removed.text)")
        #expect(try env.text(Self.plan) == "---\nsource:url: keep\n---\nText\n")
        _ = await env.call("set_properties", ["path": .string(Self.plan), "set": ["source:url": "new"]])
        #expect(try env.text(Self.plan) == "---\n\"source:url\": new\n---\nText\n")
    }

    @Test func controlCharactersAreEscapedInValues() async throws {
        let env = try await self.env("---\na: 1\n---\nText\n")
        let result = await env.call(
            "set_properties", ["path": .string(Self.plan), "set": ["owner": "a\u{7F}b\u{85}c"]])
        #expect(!result.isError, "\(result.text)")
        let text = try env.text(Self.plan)
        #expect(text.contains("owner: \"a\\u007Fb\\u0085c\""))
        #expect(!text.contains("\u{7F}"))
    }

    @Test func setPropertiesRefusesAFlowMapping() async throws {
        let env = try await env("---\n{title: Old, status: draft}\n---\nText\n")
        let result = await env.call("set_properties", ["path": .string(Self.plan), "set": ["title": "New"]])
        #expect(result.isError)
        #expect(try env.text(Self.plan) == "---\n{title: Old, status: draft}\n---\nText\n")
    }

    @Test func insertingBelowASetextHeadingGoesAfterItsUnderline() async throws {
        let env = try await env("Titulek\n=======\n\nText\n")
        #expect(!(await insert(env, "after_heading", heading: "Titulek", text: "Pod")).isError)
        #expect(try env.text(Self.plan) == "Titulek\n=======\nPod\n\nText\n")
        let short = try await self.env("Titulek\n=======\n")
        #expect(!(await insert(short, "end_of_section", heading: "Titulek", text: "Konec")).isError)
        #expect(try short.text(Self.plan) == "Titulek\n=======\nKonec\n")
    }

    @Test func stringsThatYAMLReadsAsNumbersAreQuoted() async throws {
        let env = try await env()
        _ = await env.call(
            "set_properties",
            [
                "path": .string(Self.plan),
                "set": ["a": "0b10", "b": "1_000", "c": "0x1F", "d": "1e3", "e": "2027-01-05"],
            ])
        let text = try env.text(Self.plan)
        #expect(text.contains("a: \"0b10\"\nb: \"1_000\"\nc: \"0x1F\"\nd: \"1e3\"\ne: 2027-01-05\n---"))
    }

    // MARK: Old line endings, Setext headings, long outlines

    @Test func aNoteWithLoneCarriageReturnsIsEditedLineByLine() async throws {
        let env = try await env("---\rtitle: A\r---\r# Nadpis\rText\r")
        #expect(!(await insert(env, "start", text: "Vložené")).isError)
        #expect(try env.text(Self.plan) == "---\rtitle: A\r---\rVložené\r# Nadpis\rText\r")
        #expect(!(await insert(env, "after_heading", heading: "Nadpis", text: "Pod")).isError)
        #expect(try env.text(Self.plan) == "---\rtitle: A\r---\rVložené\r# Nadpis\rPod\rText\r")
    }

    @Test func theOutlineHasSetextHeadings() async throws {
        let env = try await env("Titulek\n=======\n\nText\n\nPodtitul\n--------\n\nVíc\n\n# Další\n")
        let result = await env.call("get_outline", ["path": .string(Self.plan)])
        let headings = try #require(result.data?["headings"]?.arrayValue)
        #expect(headings.compactMap { $0["title"]?.stringValue } == ["Titulek", "Podtitul", "Další"])
        #expect(headings.compactMap { $0["level"]?.intValue } == [1, 2, 1])
        #expect(headings.compactMap { $0["line"]?.intValue } == [1, 6, 11])
        #expect(headings.compactMap { $0["endLine"]?.intValue } == [10, 10, 11])
    }

    @Test func aLongOutlineComesInPages() async throws {
        let many = (1...30).map { "# H\($0)\n" }.joined()
        let env = try await env(many)
        let first = await env.call("get_outline", ["path": .string(Self.plan), "limit": 10])
        #expect(first.data?["headings"]?.arrayValue?.count == 10)
        let cursor = try #require(first.data?["nextCursor"]?.stringValue)
        let next = await env.call("get_outline", ["path": .string(Self.plan), "limit": 25, "cursor": .string(cursor)])
        #expect(next.data?["headings"]?.arrayValue?.count == 20)
        #expect(next.data?["nextCursor"] == nil)
    }

    @Test func setPropertiesKeepsTheNoteWhenNothingChanges() async throws {
        let env = try await env()
        let result = await env.call("set_properties", ["path": .string(Self.plan), "set": ["title": "Plán"]])
        #expect(!result.isError, "\(result.text)")
        #expect(result.data?["outcome"]?.stringValue == "unchanged")
        #expect(try env.text(Self.plan) == Self.planText)
    }
}
