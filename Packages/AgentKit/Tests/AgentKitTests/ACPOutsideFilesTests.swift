import Foundation
import Testing
import VaultKit

@testable import AgentKit

private func read(_ rig: ACPHarness, _ path: String) async -> JSONValue {
    await rig.agent.call("fs/read_text_file", ["sessionId": "sess-1", "path": .string(path)])
}

/// A folder next to the vault, with the symbolic links resolved (the temporary folder of the system is one).
private func outsideFolder(of rig: ACPHarness) throws -> URL {
    let folder = rig.env.base.appendingPathComponent("elsewhere", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder.resolvingSymlinksInPath()
}

@Suite("ACP fs outside the vault")
struct ACPOutsideFilesTests {
    private let files = [
        "Plan.md": "one\n", "Personal/Diary.md": "private\n", "Secret.md.n62lock": "N62LOCK 1\n{}\nAAAA\n",
    ]

    private func harness() async throws -> ACPHarness {
        let rig = try await ACPHarness.make(files: files, excluded: ["Personal"])
        _ = try await rig.openSession()
        return rig
    }

    @Test func aFileOutsideTheVaultIsReadAndWritten() async throws {
        let rig = try await harness()
        let folder = try outsideFolder(of: rig)
        let target = folder.appendingPathComponent("sub/Other.md").path

        let written = await writeRequest(rig, target, "# Elsewhere\r\n")
        #expect(written["error"] == nil)
        // The file is written as it is, not through the rules of a note.
        #expect(try String(contentsOfFile: target, encoding: .utf8) == "# Elsewhere\r\n")
        #expect(await read(rig, target)["result"]?["content"]?.stringValue == "# Elsewhere\r\n")
        #expect(await writeRequest(rig, target, "second\n")["error"] == nil)
        #expect(await read(rig, target)["result"]?["content"]?.stringValue == "second\n")
        // Nothing of it is in the vault.
        #expect(await rig.env.proposals.proposals.isEmpty)
        #expect(!rig.env.exists("sub"))
        await rig.client.shutdown()
    }

    @Test func aMissingFolderOrADirectoryIsNotFound() async throws {
        let rig = try await harness()
        let folder = try outsideFolder(of: rig)
        let missing = await read(rig, folder.appendingPathComponent("none.md").path)
        #expect(missing["error"]?["code"]?.intValue == ACPErrorCode.resourceNotFound)
        let directory = await read(rig, folder.path)
        #expect(directory["error"]?["code"]?.intValue == ACPErrorCode.resourceNotFound)
        #expect(await writeRequest(rig, folder.path, "x")["error"] != nil)
        await rig.client.shutdown()
    }

    @Test func dotSegmentsAndRelativePathsAreStillRefused() async throws {
        let rig = try await harness()
        let folder = try outsideFolder(of: rig)
        for path in [folder.path + "/../x.md", folder.path + "/./x.md", "x.md"] {
            #expect(await read(rig, path)["error"]?["code"]?.intValue == ACPErrorCode.invalidParams, "\(path)")
            #expect(await writeRequest(rig, path, "x")["error"]?["code"]?.intValue == ACPErrorCode.invalidParams)
        }
        await rig.client.shutdown()
    }

    @Test func aLockedNoteOutsideTheVaultIsNeitherReadNorOverwritten() async throws {
        let rig = try await harness()
        let folder = try outsideFolder(of: rig)
        let locked = "N62LOCK 1\n{}\nAAAA\n"
        for (name, text) in [("Sealed.md.n62lock", locked), ("Fake.md", locked), ("Bom.md", "\u{FEFF}" + locked)] {
            try Data(text.utf8).write(to: folder.appendingPathComponent(name))
        }
        try Data("plain\n".utf8).write(to: folder.appendingPathComponent("Twin.md"))
        try Data(locked.utf8).write(to: folder.appendingPathComponent("Twin.md.n62lock"))
        for name in ["Sealed.md.n62lock", "Fake.md", "Bom.md"] {
            let path = folder.appendingPathComponent(name).path
            let response = await read(rig, path)
            #expect(response["error"] != nil, "\(name)")
            #expect(!response.text.contains("AAAA"), "\(name)")
            #expect(await writeRequest(rig, path, "overwritten\n")["error"] != nil, "\(name)")
            #expect(try String(contentsOfFile: path, encoding: .utf8).hasSuffix(locked), "\(name)")
        }
        // A plain copy beside a locked twin is not read either (it may be stale plain text of the locked note).
        let twin = await read(rig, folder.appendingPathComponent("Twin.md").path)
        #expect(twin["error"] != nil && !twin.text.contains("plain"))
        // A note with a locked twin is not written as a plain file, and a new locked file is not created.
        #expect(await writeRequest(rig, folder.appendingPathComponent("Twin.md").path, "x\n")["error"] != nil)
        #expect(await writeRequest(rig, folder.appendingPathComponent("New.md.n62lock").path, "x")["error"] != nil)
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("New.md.n62lock").path))
        await rig.client.shutdown()
    }

    @Test func aLinkIntoAnExcludedFolderOrALockedNoteIsTheVaultFile() async throws {
        let rig = try await harness()
        let folder = try outsideFolder(of: rig)
        let root = rig.env.vault.rootURL.resolvingSymlinksInPath()
        let toFolder = folder.appendingPathComponent("personal-link")
        try FileManager.default.createSymbolicLink(
            at: toFolder, withDestinationURL: root.appendingPathComponent("Personal"))
        let toLocked = folder.appendingPathComponent("locked-link.n62lock")
        try FileManager.default.createSymbolicLink(
            at: toLocked, withDestinationURL: root.appendingPathComponent("Secret.md.n62lock"))

        let viaFolder = await read(rig, toFolder.appendingPathComponent("Diary.md").path)
        #expect(viaFolder["error"]?["code"]?.intValue == ACPErrorCode.resourceNotFound)
        #expect(!viaFolder.text.contains("private"))
        #expect(await writeRequest(rig, toFolder.appendingPathComponent("Diary.md").path, "x\n")["error"] != nil)
        #expect(await writeRequest(rig, toFolder.appendingPathComponent("New.md").path, "x\n")["error"] != nil)
        #expect(await read(rig, toLocked.path)["error"] != nil)
        #expect(try rig.env.read("Personal/Diary.md") == "private\n")
        #expect(!rig.env.exists("Personal/New.md"))

        // A link to an ordinary note of the vault is that note: it is written through the vault.
        let toPlan = folder.appendingPathComponent("plan-link.md")
        try FileManager.default.createSymbolicLink(
            at: toPlan, withDestinationURL: root.appendingPathComponent("Plan.md"))
        #expect(await read(rig, toPlan.path)["result"]?["content"]?.stringValue == "one\n")
        await rig.client.shutdown()
    }

    @Test func anExcludedFolderStaysProtectedWhateverTheSpellingOfTheRoot() async throws {
        let rig = try await harness()
        let root = rig.env.vault.rootURL.standardizedFileURL.path
        for path in [
            root.uppercased() + "/Personal/Diary.md", root + "/PERSONAL/diary.md", root + "/personal/Diary.md",
        ] {
            let response = await read(rig, path)
            #expect(response["error"] != nil, "\(path)")
            #expect(!response.text.contains("private"), "\(path)")
            #expect(await writeRequest(rig, path, "x\n")["error"] != nil, "\(path)")
        }
        #expect(try rig.env.read("Personal/Diary.md") == "private\n")
        await rig.client.shutdown()
    }

    @Test func theExcludedFolderStaysHiddenInsideTheVault() async throws {
        let rig = try await harness()
        for path in ["Personal/Diary.md", "Personal/New.md", "Personal"] {
            let response = await read(rig, rig.path(path))
            #expect(response["error"]?["code"]?.intValue == ACPErrorCode.resourceNotFound, "\(path)")
            #expect(await writeRequest(rig, rig.path(path), "x")["error"] != nil, "\(path)")
        }
        #expect(try rig.env.read("Personal/Diary.md") == "private\n")
        await rig.client.shutdown()
    }

    @Test func anEmptyFileOutsideTheVaultIsReadAsEmptyText() async throws {
        let rig = try await harness()
        let target = try outsideFolder(of: rig).appendingPathComponent("Empty.md").path
        #expect(await writeRequest(rig, target, "")["error"] == nil)
        #expect(await read(rig, target)["result"]?["content"]?.stringValue == "")
        await rig.client.shutdown()
    }

    @Test func aReplacedFileKeepsItsPermissions() async throws {
        let rig = try await harness()
        let folder = try outsideFolder(of: rig)
        for mode in [0o600, 0o751] {
            let path = folder.appendingPathComponent("file-\(mode)").path
            try Data("old\n".utf8).write(to: URL(fileURLWithPath: path))
            try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: path)
            #expect(await writeRequest(rig, path, "new\n")["error"] == nil)
            let kept = try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int
            #expect(kept == mode)
        }
        await rig.client.shutdown()
    }
}
