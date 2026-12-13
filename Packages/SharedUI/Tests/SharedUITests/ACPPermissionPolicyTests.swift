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
            // At the Write level the person is asked when the change names what it touches (or names nothing).
            let names = write.toolCall.kind == .switchMode || !(write.toolCall.locations ?? []).isEmpty
            #expect(verdict(.write, write) == (names ? .ask : .deny(.unverifiable)))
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

    /// The visibility of a vault with an excluded folder, a locked note inside an ordinary folder and the usual
    /// internal folder: the names are whole paths, as the panel builds them.
    private let strict = AgentStepVisibility(
        root: AgentStepTests.root,
        isHidden: { VaultPath.folded($0).hasPrefix("deník") || VaultPath.folded($0) == "projects/locked.md" },
        protectedNames: ["Deník", "Archiv", "Projects/locked"])

    private func writeVerdict(_ command: String) -> ACPPermissionVerdict {
        ACPPermissionPolicy.verdict(level: .write, request: shell(command), visibility: strict)
    }

    @Test func atTheWriteLevelAChangeThatCannotBeCheckedIsRefusedAsUnverifiable() {
        let opaque = [
            "rm -rf Soukrom?/*", "rm .note6[2]/index.db", "cd \"$D\" && echo x > a.md", "echo x > ~/odkaz/x.md",
            "echo x > $HOME/x.md", "tee {a,b}.md", "printf 'Priv%s' ate | xargs rm -r", "python3 -c \"import os\"",
            "perl -e 'unlink q(a)'", "ruby -e 'x'", "node -e 'x'", "osascript -e 'tell app \"Finder\" to delete x'",
            "sh -c 'rm -rf $X'", "bash -c \"cd $X && rm a\"", "find . -name x -delete", "find Plans -exec rm {} +",
            "git clean -fdx", "git checkout -- .", "git reset --hard", "git stash", "git restore .",
            "rsync -a --delete src/ dst/", "grep -rl x Plans | xargs sed -i s/a/b/", "eval \"$CMD\"", "source ./x.sh",
            "echo x > /Users/someone/Documents/a.md", "(cd Plans && rm a.md)", "cat a.md | (rm b.md)",
        ]
        for command in opaque {
            #expect(writeVerdict(command) == .deny(.unverifiable), Comment(rawValue: command))
        }
        // The same commands are not asked about at the lower levels either.
        #expect(verdict(.drafts, shell("cd \"$D\" && echo x > a.md")) == .deny(.write))
    }

    @Test func atTheWriteLevelAChangeOfAProtectedPlaceOrOfAFolderThatHoldsOneIsRefusedAsProtected() {
        let protected = [
            "cd Deník && echo x > Heslo.md", "rm -rf Archiv", "rm -rf .", "rm -rf ./", "mv . ../x",
            "cp -r . /tmp/backup",
            "rm -rf Projects", "mv Projects Old", "rsync -a Projects/ /tmp/x", "chmod -R 000 .",
            "echo x > Projects/locked.md",
            "rm .note62/index.db", "cat a.md > Deník/b.md", "tar cf /tmp/a.tar .",
        ]
        for command in protected {
            #expect(writeVerdict(command) == .deny(.protected), Comment(rawValue: command))
        }
    }

    @Test func atTheWriteLevelTheUsualWorkIsLeftToThePerson() {
        let usual = [
            "git commit -m \"$(cat <<'EOF'\nFix the plan?\n\n- one [x]\n- two ~ three\nEOF\n)\"",
            "git add . && git commit -m 'Archivuj stará data' && git push", "git add -A", "git status",
            "git push origin main",
            "curl https://example.com/api?q=1", "curl -s https://example.com/x -o /tmp/x.json",
            "wget https://example.com/a.zip",
            "echo hello > Plan.md", "echo 'a ~ b ? [c]' >> Notes.md", "printf '%s' x > Out.md", "mkdir -p Plans/new",
            "mv Plan.md Plans/Plan.md", "rm Plans/old.md", "touch New.md", "swift test --package-path Packages/X",
            "make build", "npm install", "git commit -m 'Archivuj'", "echo x > /dev/null", "sed -i '' 's/a/b/' Plan.md",
            "cat <<'EOF' > Plan.md\ntext with $(rm -rf x) and `y`\nEOF",
            "git commit -m \"Fix: a? [b] ~c\"",
        ]
        for command in usual {
            #expect(writeVerdict(command) == .ask, Comment(rawValue: command))
        }
    }

    @Test func aTextThatOnlyContainsTheNameOfAFolderIsNotThatFolder() {
        let words = AgentStepVisibility(root: AgentStepTests.root, protectedNames: ["Archiv"])
        func verdict(_ command: String) -> ACPPermissionVerdict {
            ACPPermissionPolicy.verdict(level: .write, request: shell(command), visibility: words)
        }
        #expect(verdict("git commit -m 'Archivuj poznámky'") == .ask)
        #expect(verdict("echo Archivy > Plan.md") == .ask)
        #expect(verdict("git commit -m 'Smazat Archiv'") == .deny(.protected))
        #expect(verdict("echo x > Archiv/a.md") == .deny(.protected))
        #expect(verdict("echo x > Archiv-2024.md") == .deny(.protected))
        #expect(verdict("rm 'Arch'iv/a.md") == .deny(.protected))
    }

    @Test func aPlainChangeOfANoteIsLeftToThePersonAtTheWriteLevel() {
        #expect(verdict(.write, request(kind: "edit", paths: ["\(root)/Plan.md"])) == .ask)
        #expect(verdict(.write, shell("echo x > Plan.md")) == .ask)
        // A tool that names no path, or a path outside the vault, cannot be checked.
        #expect(verdict(.write, request(kind: "edit")) == .deny(.unverifiable))
        #expect(verdict(.write, request(kind: "edit", paths: ["/Users/someone/else.md"])) == .deny(.unverifiable))
    }

    @Test func everyPathOfAnEditIsLookedAtNotOnlyTheLocations() {
        // `locations` names an ordinary note, the arguments another place.
        let hidden = request(
            kind: "edit", input: ["file_path": .string("\(root)/Private/Diary.md")], paths: ["\(root)/Plan.md"])
        #expect(verdict(.write, hidden) == .deny(.protected))
        let outside = request(kind: "edit", input: ["file_path": "/Users/someone/x.md"], paths: ["\(root)/Plan.md"])
        #expect(verdict(.write, outside) == .deny(.unverifiable))
        let second = request(
            kind: "move", input: ["from": "Plan.md", "to": "Private/Plan.md"], paths: ["\(root)/Plan.md"])
        #expect(verdict(.write, second) == .deny(.protected))
    }

    @Test func aBareNameOfANote62ToolDoesNotMakeAToolOfAnotherKindARead() {
        let bare = request(kind: "other", title: "read_note", name: "read_note", input: ["path": "Plan.md"])
        #expect(verdict(.drafts, bare) == .deny(.write))
        let missing = request(kind: nil, title: "read_note", input: ["path": "Plan.md"])
        #expect(verdict(.drafts, missing) == .deny(.write))
        let qualified = request(
            kind: "other", title: "note62: read_note", name: "mcp__note62__read_note", input: ["path": "Plan.md"])
        #expect(verdict(.drafts, qualified) == .ask)
    }

    @Test func aCommandGivenAsAListOfWordsIsReadLikeAnyOther() {
        let list = request(kind: "execute", title: "run", input: ["command": ["rm", "-rf", "Private"]])
        #expect(verdict(.write, list) == .deny(.protected))
        let shellList = request(kind: "execute", title: "run", input: ["command": ["bash", "-lc", "cat Plan.md"]])
        #expect(verdict(.drafts, shellList) == .ask)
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
            request(kind: "execute", title: "cat Plan.md", input: ["command": ["a": "cat Plan.md"]]),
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

    @Test func thereIsNoStandingAllowanceAtAnyLevel() async {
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
        // Not at the Write level either: a rule the agent adds for itself would hide what it runs next.
        let inner = Seen()
        let handler = ACPLevelPermissionHandler(
            inner: inner, level: .write, visibility: { AgentStepTests.visibility() }, denied: { _ in })
        _ = await handler.decide(request(kind: "read", options: options))
        #expect(inner.offered == [.allowOnce, .rejectOnce])
    }
}
