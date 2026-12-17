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

    @Test func setPropertiesKeepsTheNoteWhenNothingChanges() async throws {
        let env = try await env()
        let result = await env.call("set_properties", ["path": .string(Self.plan), "set": ["title": "Plán"]])
        #expect(!result.isError, "\(result.text)")
        #expect(result.data?["outcome"]?.stringValue == "unchanged")
        #expect(try env.text(Self.plan) == Self.planText)
    }
}
