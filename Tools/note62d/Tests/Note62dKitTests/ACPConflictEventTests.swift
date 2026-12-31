import Foundation
import MCPKit
import Testing

@testable import Note62dKit

/// What a prompt brought: the events of the server that came before the response, and the texts of the agent.
private struct TurnResult {
    var events: [JSONValue] = []
    var texts: [String] = []
    var responded = false
}

extension AgentLink {
    /// `configure` with the events the client wants to hear.
    fileprivate func begin(events: [String], language: String? = nil) async throws {
        _ = try await next()
        let list = events.map { "\"\($0)\"" }.joined(separator: ",")
        let extra = language.map { #","language":"\#($0)""# } ?? ""
        try await send(#"{"event":"configure","excludedFolders":[],"events":[\#(list)]\#(extra)}"#)
    }

    /// A prompt for the fake agent; everything up to the response to it.
    fileprivate func turn(_ text: String, id: Int = 100) async throws -> TurnResult {
        let prompt = #"{"sessionId":"s1","prompt":[{"type":"text","text":"\#(text)"}]}"#
        try await send(#"{"jsonrpc":"2.0","id":\#(id),"method":"session/prompt","params":\#(prompt)}"#)
        var result = TurnResult()
        while let message = try await json() {
            if message["event"] != nil { result.events.append(message) }
            if let text = message["params"]?["update"]?["content"]?["text"]?.stringValue { result.texts.append(text) }
            if message["id"]?.intValue == id {
                result.responded = true
                return result
            }
        }
        return result
    }
}

struct ACPConflictEventTests {
    @Test func theConfigureMessageAsksForEventsAndIgnoresNamesItDoesNotKnow() {
        let asked = ACPConfigure(#"{"event":"configure","events":["conflict","later"]}"#)
        #expect(asked?.wantsConflictEvents == true)
        let silent = ACPConfigure(#"{"event":"configure"}"#)
        #expect(silent?.wantsConflictEvents == false)
        #expect(ACPConfigure(#"{"event":"configure","events":"conflict"}"#) == nil)
        let tooMany = (0...ACPConfigure.maxEvents).map { "\"e\($0)\"" }.joined(separator: ",")
        #expect(ACPConfigure(#"{"event":"configure","events":[\#(tooMany)]}"#) == nil)
    }

    /// A client without the field (an older app) keeps the word it always had; a field this server does not know, or a
    /// value it cannot use, never refuses the client (an older server sees `language` this way).
    @Test func theConfigureMessageMayCarryTheLanguageOfTheClient() {
        func word(_ fields: String) -> String? {
            ACPConfigure(#"{"event":"configure"\#(fields)}"#)?.language.conflictWord
        }
        #expect(word("") == "konflikt")
        #expect(word(#","language":"cs""#) == "konflikt")
        #expect(word(#","language":"cs-CZ""#) == "konflikt")
        for code in ["en", "de", "es", "fr", "xx"] { #expect(word(#","language":"\#(code)""#) == "conflict") }
        #expect(word(#","language":7"#) == "konflikt")
        #expect(word(#","later":{"a":[1]}"#) == "konflikt")
    }

    @Test(.timeLimit(.minutes(1)), arguments: [("en", "conflict"), ("cs", "konflikt"), (nil, "konflikt")])
    func theCopyIsNamedInTheLanguageOfTheClient(language: String?, word: String) async throws {
        let env = try await Env.withAgent()
        let root = env.root
        let told = LineBox()
        try await env.live { port in
            try await connectAgent(port: port) { link in
                try await link.begin(events: ["conflict"], language: language)
                try await link.open()
                try "# Plán\n\nsomebody else\n".write(
                    to: root.appendingPathComponent("Plán.md"), atomically: false, encoding: .utf8)
                let turn = try await link.turn("write Plán.md the agent changed it")
                if let copy = turn.events.first?["copy"]?.stringValue { told.add(copy) }
            }
            try await env.sessionsEnded()
        }
        let copy = try #require(told.lines.first)
        #expect(copy.hasPrefix("Plán (\(word) fake "))
        #expect(vaultFiles(root)[copy] != nil)
    }

    @Test(.timeLimit(.minutes(1))) func aConflictIsToldToTheClientBeforeTheTurnEnds() async throws {
        let env = try await Env.withAgent()
        let root = env.root
        try await env.live { port in
            try await connectAgent(port: port) { link in
                try await link.begin(events: ["conflict"])
                try await link.open()
                // Another client changes the note after the server made the copy the agent works on.
                try "# Plán\n\nsomebody else\n".write(
                    to: root.appendingPathComponent("Plán.md"), atomically: false, encoding: .utf8)
                let turn = try await link.turn("write Plán.md the agent changed it")
                #expect(turn.responded)
                #expect(turn.events.count == 1)
                #expect(turn.events.first?["event"]?.stringValue == "conflict")
                #expect(turn.events.first?["path"]?.stringValue == "Plán.md")
                let copy = turn.events.first?["copy"]?.stringValue ?? ""
                #expect(copy.hasPrefix("Plán (konflikt fake ") && copy.hasSuffix(").md"))
                #expect(turn.events.first?["deleted"] == nil)
                // The vault is not overwritten; the copy is saved when the session ends, under the name told.
                let current = vaultFiles(root)["Plán.md"].flatMap { String(data: $0, encoding: .utf8) }
                #expect(current?.contains("somebody else") == true)
            }
            try await env.sessionsEnded()
            let files = vaultFiles(root)
            let saved = files.keys.filter { $0.hasPrefix("Plán (konflikt fake ") }
            #expect(saved.count == 1)
            let text = saved.first.flatMap { files[$0] }.flatMap { String(data: $0, encoding: .utf8) }
            #expect(text?.contains("agent changed it") == true)
        }
    }

    @Test(.timeLimit(.minutes(1))) func theNameToldToTheClientIsTheNameOfTheSavedCopy() async throws {
        let env = try await Env.withAgent()
        let root = env.root
        let told = LineBox()
        try await env.live { port in
            try await connectAgent(port: port) { link in
                try await link.begin(events: ["conflict"])
                try await link.open()
                try "# Plán\n\nsomebody else\n".write(
                    to: root.appendingPathComponent("Plán.md"), atomically: false, encoding: .utf8)
                let turn = try await link.turn("write Plán.md first version")
                if let copy = turn.events.first?["copy"]?.stringValue { told.add(copy) }
            }
            try await env.sessionsEnded()
        }
        #expect(told.lines.count == 1)
        #expect(told.lines.first.map { vaultFiles(root)[$0] != nil } == true)
    }

    @Test(.timeLimit(.minutes(1))) func aDeletedNoteThatChangedInTheVaultIsToldWithoutACopy() async throws {
        let env = try await Env.withAgent()
        let root = env.root
        try await env.live { port in
            try await connectAgent(port: port) { link in
                try await link.begin(events: ["conflict"])
                try await link.open()
                try "# Plán\n\nsomebody else\n".write(
                    to: root.appendingPathComponent("Plán.md"), atomically: false, encoding: .utf8)
                let turn = try await link.turn("delete Plán.md")
                #expect(turn.events.count == 1)
                #expect(turn.events.first?["path"]?.stringValue == "Plán.md")
                #expect(turn.events.first?["copy"] == nil)
                #expect(turn.events.first?["deleted"]?.boolValue == true)
            }
            try await env.sessionsEnded()
        }
    }

    @Test(.timeLimit(.minutes(1))) func aClientThatDidNotAskGetsNoEventAndAWriteWithoutConflictGetsNone() async throws {
        let env = try await Env.withAgent()
        let root = env.root
        try await env.live { port in
            try await connectAgent(port: port) { link in
                try await link.begin()
                try await link.open()
                try "# Plán\n\nsomebody else\n".write(
                    to: root.appendingPathComponent("Plán.md"), atomically: false, encoding: .utf8)
                let turn = try await link.turn("write Plán.md the agent changed it")
                #expect(turn.responded && turn.events.isEmpty)
            }
            try await env.sessionsEnded()
        }
        let quiet = try await Env.withAgent()
        try await quiet.live { port in
            try await connectAgent(port: port) { link in
                try await link.begin(events: ["conflict"])
                try await link.open()
                // A note that nobody else changed is not a conflict.
                let turn = try await link.turn("write Nová.md fresh")
                #expect(turn.responded && turn.events.isEmpty)
            }
        }
    }
}
