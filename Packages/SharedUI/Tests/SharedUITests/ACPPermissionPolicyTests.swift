import AgentKit
import Foundation
import Testing
import VaultKit

@testable import SharedUI

/// Which permission requests of an ACP agent the person is asked about, by the level (docs/08, "Zápis mimo Note62").
@Suite struct ACPPermissionPolicyTests {
    private let visibility = AgentStepTests.visibility()
    private let root = AgentStepTests.root.path

    private func request(
        kind: String?, title: String = "Tool", name: String? = nil, input: JSONValue? = nil, paths: [String] = []
    ) -> ACPPermissionRequest {
        var call: [String: JSONValue] = ["toolCallId": "call-1", "title": .string(title)]
        if let kind { call["kind"] = .string(kind) }
        if let name { call["name"] = .string(name) }
        if let input { call["rawInput"] = input }
        if !paths.isEmpty { call["locations"] = .array(paths.map { ["path": .string($0)] }) }
        let tool = ACPToolCall(json: .object(call))
        return ACPPermissionRequest(
            sessionID: "s", toolCall: tool!,
            options: [
                ACPPermissionOption(id: "yes", name: "Allow", kind: .allowOnce),
                ACPPermissionOption(id: "no", name: "Reject", kind: .rejectOnce),
            ])
    }

    private func shell(_ command: String) -> ACPPermissionRequest {
        request(kind: "execute", title: command, input: ["command": .string(command)])
    }

    private func verdict(_ level: AgentPermissionLevel, _ request: ACPPermissionRequest) -> ACPPermissionVerdict {
        ACPPermissionPolicy.verdict(level: level, request: request, visibility: visibility)
    }

    // MARK: Reads are the person's to decide

    @Test func plainReadsAreAskedAtEveryLevel() {
        let reads = [
            request(kind: "read", paths: ["\(root)/Plan.md"]),
            request(kind: "search", input: ["pattern": "apples"]),
            request(kind: "think"),
            request(kind: "fetch", title: "Fetch a page"),
            shell("cat Plan.md"),
            shell("ls -la Projects"),
            shell("rg -n garden Projects | head -20"),
            shell("cd ./Projects && cat Plan.md"),
        ]
        for level in AgentPermissionLevel.allCases {
            for read in reads {
                #expect(verdict(level, read) == .ask, "\(level) \(read.toolCall.title ?? "")")
            }
        }
    }

    // MARK: Writes at the levels Read and Drafts

    @Test func theToolsOfTheAgentThatWriteAreRefusedAtDraftsAndRead() {
        let writes = [
            request(kind: "edit", paths: ["\(root)/Plan.md"]),
            request(kind: "delete", paths: ["\(root)/Plan.md"]),
            request(kind: "move", paths: ["\(root)/Plan.md"]),
            request(kind: "other"),
            request(kind: "switch_mode"),
            request(kind: nil),
            request(kind: "something-new"),
        ]
        for write in writes {
            #expect(verdict(.drafts, write) == .deny(.write))
            #expect(verdict(.read, write) == .deny(.readOnly))
            #expect(verdict(.write, write) == .ask)
        }
    }

    @Test func aShellThatIsNotAPlainReadIsRefused() {
        let commands = [
            "sed -i 's/a/b/' Plan.md", "echo x > Plan.md", "echo x >> Plan.md", "cat a.md | tee Plan.md",
            "cat Plan.md > Copy.md", "cat Plan.md && rm Plan.md", "cat Plan.md; rm Plan.md", "cat Plan.md & rm Plan.md",
            "cat $(rm Plan.md)", "cat `rm Plan.md`", "rm -rf .", "mv Plan.md Old.md", "cp Plan.md Old.md",
            "python3 -c \"open('Plan.md','w').write('x')\"", "git commit -am x", "touch New.md",
            "sort -o Plan.md Plan.md",
            "sed -n 1p -i Plan.md", "find . -name '*.md' -delete", "find . -exec rm {} +", "cd $HOME && rm Plan.md",
            "cd \"$DIR\" && cat Plan.md", "cd - && rm Plan.md", "FOO=1 rm Plan.md", "bash -c 'rm Plan.md'",
            "tee Plan.md", "dd of=Plan.md", "ln -sf /etc/passwd Plan.md", "cat Plan.md\nrm Plan.md", "",
        ]
        for command in commands {
            #expect(verdict(.drafts, shell(command)) == .deny(.write), "drafts: \(command)")
            #expect(verdict(.read, shell(command)) == .deny(.readOnly), "read: \(command)")
        }
    }

    @Test func aCallThatSaysItReadsButCarriesTextToWriteIsRefused() {
        let calls = [
            request(kind: "read", input: ["path": "Plan.md", "content": "new text"]),
            request(kind: "search", input: ["pattern": "x", "new_string": "y"]),
            request(kind: "think", input: ["edits": [["old_string": "a", "new_string": "b"]]]),
            request(kind: "fetch", input: ["url": "https://example.com", "patch": "x"]),
        ]
        for call in calls {
            #expect(verdict(.drafts, call) == .deny(.write))
            #expect(verdict(.read, call) == .deny(.readOnly))
        }
    }

    @Test func aToolNamedLikeAProposalIsStillTheAgentsOwn() {
        // Note62 offers ACP agents no `propose_edit`: they write through `fs/write_text_file`.
        let borrowed = request(kind: "edit", title: "note62: propose_edit", name: "mcp__note62__propose_edit")
        #expect(verdict(.drafts, borrowed) == .deny(.write))
        #expect(verdict(.read, borrowed) == .deny(.readOnly))
    }

    // MARK: Writes with a target that cannot be seen, kinds as an upper bound (review of #180)

    @Test func atTheWriteLevelAChangeWithAnOpaqueTargetIsRefused() {
        let opaque = [
            "cd Deník && echo x > Heslo.md", "rm -rf Soukrom?/*", "rm .note6[2]/index.db", "cd \"$D\" && echo x > a.md",
            "echo x > ~/odkaz/x.md", "echo x > $HOME/x.md", "tee {a,b}.md",
        ]
        for command in opaque {
            let verdict = verdict(.write, shell(command))
            #expect(verdict == .deny(.protected), Comment(rawValue: command))
        }
        // The same commands are not asked about at the lower levels either.
        #expect(verdict(.drafts, shell("cd \"$D\" && echo x > a.md")) == .deny(.write))
    }

    @Test func aPlainChangeOfANoteIsLeftToThePersonAtTheWriteLevel() {
        #expect(verdict(.write, request(kind: "edit", paths: ["\(root)/Plan.md"])) == .ask)
        // A shell command that redirects its output is not read to the end by Note62: it is refused at the Write level too.
        #expect(verdict(.write, shell("echo x > Plan.md")) == .deny(.protected))
    }

    @Test func theDeclaredKindIsAnUpperBound() {
        for kind in ["edit", "delete", "move", "switch_mode"] {
            // The title and the tool name of a harmless read do not make it one.
            let call = request(kind: kind, title: "Read Plan.md", name: "mcp__note62__read_note", paths: [])
            #expect(verdict(.drafts, call) == .deny(.write), Comment(rawValue: kind))
            #expect(verdict(.read, call) == .deny(.readOnly), Comment(rawValue: kind))
        }
    }

    @Test func anExecuteWithoutACommandTextIsAWrite() {
        let calls = [
            request(kind: "execute", title: "cat Plan.md"),
            request(kind: "execute", title: "cat Plan.md", input: ["command": ["cat", "Plan.md"]]),
            request(kind: "execute", title: "ls", input: ["other": "ls"]),
        ]
        for call in calls { #expect(verdict(.drafts, call) == .deny(.write)) }
    }

    @Test func aReadThatCarriesACommandIsAWrite() {
        let calls = [
            request(kind: "read", input: ["command": "rm Plan.md"]),
            request(kind: "search", input: ["cmd": "rm Plan.md"]),
            request(kind: "fetch", input: ["options": ["command": "touch x"]]),
        ]
        for call in calls { #expect(verdict(.drafts, call) == .deny(.write)) }
    }

    @Test func aReadOfAProtectedPlaceIsRefusedNotAskedAbout() {
        let paths = ["\(root)/Private/Diary.md", "\(root)/Secret/Diary.md.n62lock", "\(root)/.note62/index.db"]
        for path in paths {
            for level in AgentPermissionLevel.allCases {
                #expect(verdict(level, request(kind: "read", paths: [path])) == .deny(.protected), "\(level) \(path)")
            }
        }
        #expect(verdict(.write, shell("cat Private/Diary.md")) == .deny(.protected))
    }

    // MARK: Protected places, at every level

    @Test func nothingMayWriteToAProtectedPlaceWhateverTheLevel() {
        let paths = [
            "\(root)/Private/Diary.md", "\(root)/private/diary.md", "\(root)/Secret/Diary.md",
            "\(root)/Secret/Diary.md.n62lock", "\(root)/.note62/index.db", "\(root)/.NOTE62/index.db",
        ]
        for path in paths {
            for kind in ["edit", "delete", "move"] {
                for level in AgentPermissionLevel.allCases {
                    #expect(verdict(level, request(kind: kind, paths: [path])) == .deny(.protected), "\(level) \(path)")
                }
            }
        }
        for command in ["echo x > Private/Diary.md", "rm -rf .note62", "sed -i s/a/b/ Secret/Diary.md"] {
            #expect(verdict(.write, shell(command)) == .deny(.protected), Comment(rawValue: command))
        }
    }

    @Test func aProtectedFolderIsRecognizedInAnyUnicodeFormAndCase() {
        let hidden = AgentStepTests.visibility(hidden: ["Caf\u{E9}"])
        for path in ["Cafe\u{301}/Note.md", "CAF\u{C9}/Note.md", "caf\u{E9}/note.md"] {
            let call = request(kind: "edit", paths: ["\(root)/\(path)"])
            #expect(
                ACPPermissionPolicy.verdict(level: .write, request: call, visibility: hidden) == .deny(.protected),
                Comment(rawValue: path))
        }
        let command = shell("echo x > Cafe\u{301}/Note.md")
        #expect(ACPPermissionPolicy.verdict(level: .write, request: command, visibility: hidden) == .deny(.protected))
    }

    @Test func aWriteToAnOrdinaryNoteIsLeftToThePersonAtWrite() {
        #expect(verdict(.write, request(kind: "edit", paths: ["\(root)/Plan.md"])) == .ask)
        #expect(verdict(.write, shell("sed -i 's/a/b/' Plan.md")) == .ask)
    }

    @Test func aWriteOutsideTheVaultIsRefusedWithoutTheWriteLevel() {
        let outside = request(kind: "edit", paths: ["/etc/hosts"])
        #expect(verdict(.drafts, outside) == .deny(.write))
        #expect(verdict(.read, outside) == .deny(.readOnly))
        let linked = request(kind: "edit", paths: ["\(root)/Notes/../../outside.md"])
        #expect(verdict(.drafts, linked) == .deny(.write))
    }

    @Test func theDefaultLevelIsTheStrictestOneThatLetsTheAgentChangeAnything() {
        #expect(AgentSettings().permission == .drafts)
        #expect(AgentPermissionLevel.standard == .drafts)
    }
}

@Suite struct ACPLevelPermissionHandlerTests {
    private final class Asked: ACPPermissionHandler, @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        var requests: Int { lock.withLock { count } }
        func decide(_ request: ACPPermissionRequest) async -> ACPPermissionDecision {
            lock.withLock { count += 1 }
            return .selected(optionID: "yes")
        }
    }

    private final class Denials: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [ACPPermissionDenial] = []
        var all: [ACPPermissionDenial] { lock.withLock { items } }
        func add(_ denial: ACPPermissionDenial) { lock.withLock { items.append(denial) } }
    }

    private func request(
        kind: String,
        options: [ACPPermissionOption] = [
            ACPPermissionOption(id: "yes", name: "Allow", kind: .allowOnce),
            ACPPermissionOption(id: "always", name: "Reject always", kind: .rejectAlways),
            ACPPermissionOption(id: "no", name: "Reject", kind: .rejectOnce),
        ]
    ) -> ACPPermissionRequest {
        let call = ACPToolCall(
            json: [
                "toolCallId": "c", "title": "Write", "kind": .string(kind),
                "locations": [["path": .string("\(AgentStepTests.root.path)/Plan.md")]],
            ])
        return ACPPermissionRequest(sessionID: "s", toolCall: call!, options: options)
    }

    @Test func aRefusedRequestGetsTheRejectOnceOptionAndNeverReachesThePerson() async {
        let inner = Asked()
        let denials = Denials()
        let handler = ACPLevelPermissionHandler(
            inner: inner, level: .drafts, visibility: { AgentStepTests.visibility() }, denied: { denials.add($0) })
        let decision = await handler.decide(request(kind: "edit"))
        #expect(decision == .selected(optionID: "no"))
        #expect(inner.requests == 0)
        #expect(denials.all == [.write])
    }

    @Test func withoutARejectOnceOptionTheRequestIsCancelledNotRejectedForGood() async {
        let inner = Asked()
        let handler = ACPLevelPermissionHandler(
            inner: inner, level: .read, visibility: { AgentStepTests.visibility() }, denied: { _ in })
        let only = [ACPPermissionOption(id: "always", name: "Reject always", kind: .rejectAlways)]
        let decision = await handler.decide(request(kind: "execute", options: only))
        #expect(decision == .cancelled)
        #expect(inner.requests == 0)
    }

    @Test func aRequestThatMayBeAnsweredGoesToThePerson() async {
        let inner = Asked()
        let handler = ACPLevelPermissionHandler(
            inner: inner, level: .drafts, visibility: { AgentStepTests.visibility() }, denied: { _ in })
        let decision = await handler.decide(request(kind: "read"))
        #expect(decision == .selected(optionID: "yes"))
        #expect(inner.requests == 1)
    }

    @Test func aWriteAtTheWriteLevelGoesToThePerson() async {
        let inner = Asked()
        let handler = ACPLevelPermissionHandler(
            inner: inner, level: .write, visibility: { AgentStepTests.visibility() }, denied: { _ in })
        _ = await handler.decide(request(kind: "edit"))
        #expect(inner.requests == 1)
    }

    @Test func withoutAViewOfWhatIsProtectedTheRequestIsRefused() async {
        let inner = Asked()
        let denials = Denials()
        let handler = ACPLevelPermissionHandler(
            inner: inner, level: .write, visibility: { nil }, denied: { denials.add($0) })
        let decision = await handler.decide(request(kind: "read"))
        #expect(decision == .selected(optionID: "no"))
        #expect(inner.requests == 0)
        #expect(denials.all == [.write])
    }

    private final class Seen: ACPPermissionHandler, @unchecked Sendable {
        private let lock = NSLock()
        private var kinds: [ACPPermissionOptionKind] = []
        var offered: [ACPPermissionOptionKind] { lock.withLock { kinds } }
        func decide(_ request: ACPPermissionRequest) async -> ACPPermissionDecision {
            lock.withLock { kinds = request.options.map(\.kind) }
            return .selected(optionID: "yes")
        }
    }

    @Test func belowTheWriteLevelThereIsNoStandingAllowance() async {
        let options = [
            ACPPermissionOption(id: "yes", name: "Allow", kind: .allowOnce),
            ACPPermissionOption(id: "always", name: "Allow always", kind: .allowAlways),
            ACPPermissionOption(id: "no", name: "Reject", kind: .rejectOnce),
        ]
        for level in [AgentPermissionLevel.read, .drafts] {
            let inner = Seen()
            let handler = ACPLevelPermissionHandler(
                inner: inner, level: level, visibility: { AgentStepTests.visibility() }, denied: { _ in })
            _ = await handler.decide(request(kind: "read", options: options))
            #expect(inner.offered == [.allowOnce, .rejectOnce], "\(level)")
        }
        let inner = Seen()
        let handler = ACPLevelPermissionHandler(
            inner: inner, level: .write, visibility: { AgentStepTests.visibility() }, denied: { _ in })
        _ = await handler.decide(request(kind: "read", options: options))
        #expect(inner.offered.contains(.allowAlways))
    }
}
