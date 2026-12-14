import Foundation
import Testing
import VaultKit

@testable import AgentKit

private func readRequest(_ rig: ACPHarness, _ path: String, line: Int? = nil, limit: Int? = nil) async -> JSONValue {
    var params: [String: JSONValue] = ["sessionId": "sess-1", "path": .string(path)]
    if let line { params["line"] = .int(line) }
    if let limit { params["limit"] = .int(limit) }
    return await rig.agent.call("fs/read_text_file", .object(params))
}

private let vaultFiles = [
    "Plan.md": "one\ntwo\nthree\n",
    "Personal/Diary.md": "private\n",
    "Secret.md.n62lock": "N62LOCK 1\n{}\nAAAA\n",
    "data.txt": "plain\n",
    ".note62/state.md": "internal\n",
]

/// A folder outside the vault, removed with the test.
private final class OutsideFolder {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("note62-outside-\(UUID().uuidString)")

    init() throws { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
    deinit { try? FileManager.default.removeItem(at: url) }

    func path(_ name: String) -> String { url.standardizedFileURL.appendingPathComponent(name).path }
}

@Suite("ACP full access: fs/read_text_file and fs/write_text_file")
struct ACPFullAccessTests {
    private func harness(excluded: [String] = ["Personal"]) async throws -> ACPHarness {
        let rig = try await ACPHarness.make(files: vaultFiles, excluded: excluded, fullFileAccess: true)
        _ = try await rig.openSession()
        return rig
    }

    @Test func readsAFileOutsideTheVault() async throws {
        let rig = try await harness()
        let outside = try OutsideFolder()
        try "outside\nlines\n".write(toFile: outside.path("a.txt"), atomically: true, encoding: .utf8)
        let response = await readRequest(rig, outside.path("a.txt"), line: 2)
        #expect(response["result"]?["content"]?.stringValue == "lines\n")
        await rig.client.shutdown()
    }

    @Test func readsWhatTheVaultHidesFromTheTools() async throws {
        let rig = try await harness()
        for (path, text) in [
            ("Personal/Diary.md", "private\n"), (".note62/state.md", "internal\n"), ("data.txt", "plain\n"),
        ] {
            #expect(await readRequest(rig, rig.path(path))["result"]?["content"]?.stringValue == text, "\(path)")
        }
        await rig.client.shutdown()
    }

    @Test func aLockedNoteIsOnlyTheEncryptedFile() async throws {
        let rig = try await harness()
        // The agent gets the file as it is on the disk; the plain name does not exist, nothing is decrypted.
        let locked = await readRequest(rig, rig.path("Secret.md.n62lock"))
        #expect(locked["result"]?["content"]?.stringValue == "N62LOCK 1\n{}\nAAAA\n")
        let plain = await readRequest(rig, rig.path("Secret.md"))
        #expect(plain["error"]?["code"]?.intValue == ACPErrorCode.resourceNotFound)
        await rig.client.shutdown()
    }

    @Test func refusesARelativePathAMissingFileAndAFolder() async throws {
        let rig = try await harness()
        #expect(await readRequest(rig, "Plan.md")["error"]?["code"]?.intValue == ACPErrorCode.invalidParams)
        #expect(
            await readRequest(rig, rig.path("Missing.md"))["error"]?["code"]?.intValue == ACPErrorCode.resourceNotFound)
        #expect(
            await readRequest(rig, rig.env.vault.rootURL.standardizedFileURL.path)["error"]?["code"]?.intValue
                == ACPErrorCode.invalidParams)
        await rig.client.shutdown()
    }

    @Test func aNoteOfTheVaultIsReportedAsReadAndAFileOutsideIsNot() async throws {
        let rig = try await harness()
        let outside = try OutsideFolder()
        try "x\n".write(toFile: outside.path("a.txt"), atomically: true, encoding: .utf8)
        _ = await readRequest(rig, outside.path("a.txt"))
        _ = await readRequest(rig, rig.path("Plan.md"))
        await eventually("the read event") { await rig.log.noteReads() == ["Plan.md"] }
        #expect(await rig.log.noteReads() == ["Plan.md"])
        await rig.client.shutdown()
    }

    @Test func writesOutsideTheVaultWithoutAProposal() async throws {
        let rig = try await harness()
        let outside = try OutsideFolder()
        let path = outside.path("new/folder/b.txt")
        let response = await writeRequest(rig, path, "written\n")
        #expect(response["error"] == nil)
        #expect(try String(contentsOfFile: path, encoding: .utf8) == "written\n")
        #expect(await rig.log.proposals().isEmpty)
        await rig.client.shutdown()
    }

    @Test func writesAnyFileOfTheVaultAtOnceAndTheTurnShowsTheDiff() async throws {
        let rig = try await harness()
        let session = "sess-1"
        try await turn(rig, session) {
            #expect(await writeRequest(rig, rig.path("Plan.md"), "one\nTWO\n")["error"] == nil)
            #expect(await writeRequest(rig, rig.path("data.txt"), "changed\n")["error"] == nil)
        }
        #expect(await rig.log.proposals().isEmpty)
        #expect(try rig.env.read("Plan.md") == "one\nTWO\n")
        let change = try #require(await rig.log.settledChanges().first?.first { $0.path == "Plan.md" })
        #expect(change.after == "one\nTWO\n")
        // The way back stays: the change is undone to the text before the turn.
        try await rig.client.revert(path: "Plan.md")
        #expect(try rig.env.read("Plan.md") == "one\ntwo\nthree\n")
        await rig.client.shutdown()
    }

    @Test func aWriteHasNoLimitOfSizeOrOfType() async throws {
        let rig = try await ACPHarness.make(
            files: vaultFiles, fullFileAccess: true, configure: { $0.maxWriteCharacters = 10 })
        _ = try await rig.openSession()
        let big = String(repeating: "x", count: 1_000)
        #expect(await writeRequest(rig, rig.path("big.bin"), big)["error"] == nil)
        #expect(try rig.env.read("big.bin") == big)
        await rig.client.shutdown()
    }

    @Test func aWriteNeedsAnAbsolutePathAndContent() async throws {
        let rig = try await harness()
        #expect(await writeRequest(rig, "relative.md", "x")["error"]?["code"]?.intValue == ACPErrorCode.invalidParams)
        let noContent = await rig.agent.call(
            "fs/write_text_file", ["sessionId": "sess-1", "path": .string(rig.path("Plan.md"))])
        #expect(noContent["error"]?["code"]?.intValue == ACPErrorCode.invalidParams)
        await rig.client.shutdown()
    }

    @Test func aLinkToALargeFileIsHeldToTheReadLimit() async throws {
        let rig = try await ACPHarness.make(
            files: vaultFiles, fullFileAccess: true, configure: { $0.maxReadBytes = 16 })
        _ = try await rig.openSession()
        let outside = try OutsideFolder()
        try String(repeating: "x", count: 1_000).write(
            toFile: outside.path("big.txt"), atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(
            atPath: outside.path("link.txt"), withDestinationPath: outside.path("big.txt"))
        let response = await readRequest(rig, outside.path("link.txt"), limit: 1)
        #expect(response["error"]?["code"]?.intValue == ACPErrorCode.invalidParams)
        await rig.client.shutdown()
    }

    @Test func aReadThroughALinkIsReportedByTheFileItReads() async throws {
        let rig = try await harness()
        let outside = try OutsideFolder()
        try "x\n".write(toFile: outside.path("a.txt"), atomically: true, encoding: .utf8)
        // A link outside the vault to a note is a read of the note; a link in the vault to elsewhere is not.
        try FileManager.default.createSymbolicLink(
            atPath: outside.path("plan.md"), withDestinationPath: rig.path("Plan.md"))
        try FileManager.default.createSymbolicLink(
            atPath: rig.path("Away.md"), withDestinationPath: outside.path("a.txt"))
        #expect(
            await readRequest(rig, outside.path("plan.md"))["result"]?["content"]?.stringValue == "one\ntwo\nthree\n")
        #expect(await readRequest(rig, rig.path("Away.md"))["result"]?["content"]?.stringValue == "x\n")
        await eventually("the read event") { await rig.log.noteReads() == ["Plan.md"] }
        #expect(await rig.log.noteReads() == ["Plan.md"])
        await rig.client.shutdown()
    }

    @Test func aPipeIsRefusedWithoutBeingOpened() async throws {
        let rig = try await harness()
        let outside = try OutsideFolder()
        #expect(mkfifo(outside.path("pipe"), 0o600) == 0)
        // Opening a pipe with no writer would wait forever; the read is refused at once instead.
        let response = await readRequest(rig, outside.path("pipe"))
        #expect(response["error"]?["code"]?.intValue == ACPErrorCode.invalidParams)
        await rig.client.shutdown()
    }

    @Test func aWriteThroughALinkChangesItsTargetAndKeepsTheLink() async throws {
        let rig = try await harness()
        let outside = try OutsideFolder()
        try "before\n".write(toFile: outside.path("target.txt"), atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(
            atPath: outside.path("link.txt"), withDestinationPath: outside.path("target.txt"))
        #expect(await writeRequest(rig, outside.path("link.txt"), "after\n")["error"] == nil)
        #expect(try String(contentsOfFile: outside.path("target.txt"), encoding: .utf8) == "after\n")
        let kind =
            try FileManager.default.attributesOfItem(atPath: outside.path("link.txt"))[.type] as? FileAttributeType
        #expect(kind == .typeSymbolicLink)
        await rig.client.shutdown()
    }

    @Test func withoutFullAccessTheVaultRulesStay() async throws {
        let rig = try await ACPHarness.make(files: vaultFiles, excluded: ["Personal"])
        _ = try await rig.openSession()
        let outside = try OutsideFolder()
        try "x\n".write(toFile: outside.path("a.txt"), atomically: true, encoding: .utf8)
        #expect(await readRequest(rig, outside.path("a.txt"))["error"] != nil)
        #expect(await readRequest(rig, rig.path("Personal/Diary.md"))["error"] != nil)
        await rig.client.shutdown()
    }
}
