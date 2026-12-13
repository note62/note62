import Foundation
import LockKit
import Testing

@testable import N62CLI

struct LockCommandTests {
    let workspace: Workspace
    let secret = "correct horse battery staple"
    var password: [String: String] { [PasswordSource.variable: secret] }

    init() throws {
        workspace = try Workspace()
        try workspace.write("Tajne/Hesla.md", "---\ntitle: Hesla\n---\n\n# Hesla\n\nWi-Fi: tajneheslo123\n")
    }

    @Test func lockAndUnlockRoundTrip() async throws {
        let original = try workspace.read("Tajne/Hesla.md")
        let lock = await n62(["lock", workspace.path("Tajne/Hesla.md")], variables: password)
        #expect(lock.code == 0, "\(lock.err)")
        #expect(lock.out.contains("Created the key pair"))
        #expect(!workspace.exists("Tajne/Hesla.md"))
        let lockedText = try workspace.read("Tajne/Hesla.md.n62lock")
        #expect(lockedText.hasPrefix("N62LOCK 1\n"))
        #expect(!lockedText.contains("tajneheslo123"))
        #expect(workspace.exists(".note62/locked.json"))

        let unlock = await n62(["unlock", workspace.path("Tajne/Hesla.md.n62lock")], variables: password)
        #expect(unlock.code == 0, "\(unlock.err)")
        #expect(try workspace.read("Tajne/Hesla.md") == original)
        #expect(!workspace.exists("Tajne/Hesla.md.n62lock"))
    }

    @Test func secondLockNeedsNoPassword() async throws {
        #expect(await n62(["lock", workspace.path("Tajne/Hesla.md")], variables: password).code == 0)
        try workspace.write("Tajne/Druha.md", "druha poznamka\n")
        let second = await n62(["lock", workspace.path("Tajne/Druha.md")])  // no password anywhere
        #expect(second.code == 0, "\(second.err)")
        #expect(!second.out.contains("Created the key pair"))
        #expect(second.prompts.isEmpty)
        let unlock = await n62(["unlock", workspace.path("Tajne/Druha.md.n62lock")], variables: password)
        #expect(unlock.code == 0)
        #expect(try workspace.read("Tajne/Druha.md") == "druha poznamka\n")
    }

    @Test func passwordCanComeFromStandardInput() async throws {
        let lock = await n62(["lock", workspace.path("Tajne/Hesla.md")], secrets: [secret])
        #expect(lock.code == 0, "\(lock.err)")
        let unlock = await n62(["unlock", workspace.path("Tajne/Hesla.md.n62lock")], secrets: [secret])
        #expect(unlock.code == 0, "\(unlock.err)")
        #expect(workspace.exists("Tajne/Hesla.md"))
    }

    @Test func aTerminalAsksForANewPasswordTwice() async throws {
        let mismatch = await n62(
            ["lock", workspace.path("Tajne/Hesla.md")], secrets: ["one", "two"], interactive: true)
        #expect(mismatch.code == 1)
        #expect(mismatch.err.contains("do not match"))
        #expect(workspace.exists("Tajne/Hesla.md"))
        #expect(!workspace.exists(".note62/locked.json"))
        let ok = await n62(["lock", workspace.path("Tajne/Hesla.md")], secrets: ["same", "same"], interactive: true)
        #expect(ok.code == 0, "\(ok.err)")
        #expect(ok.prompts.count == 2)
    }

    @Test func thePasswordIsNeverAnArgument() async throws {
        for option in ["--password", "-p", "--pass"] {
            let result = await n62(["lock", workspace.path("Tajne/Hesla.md"), option, secret])
            #expect(result.code == 2)
            #expect(workspace.exists("Tajne/Hesla.md"))
        }
        #expect(await n62(["unlock", workspace.path("x.md.n62lock"), "--password", secret]).code == 2)
    }

    @Test func wrongPasswordFailsAndKeepsTheLockedFile() async throws {
        #expect(await n62(["lock", workspace.path("Tajne/Hesla.md")], variables: password).code == 0)
        let result = await n62(
            ["unlock", workspace.path("Tajne/Hesla.md.n62lock")], variables: [PasswordSource.variable: "wrong"])
        #expect(result.code == 1)
        #expect(result.err == "n62: error: wrong password\n")
        #expect(result.out.isEmpty)
        #expect(workspace.exists("Tajne/Hesla.md.n62lock"))
        #expect(!workspace.exists("Tajne/Hesla.md"))
    }

    @Test func missingPasswordFailsWithoutOutputFiles() async throws {
        #expect(await n62(["lock", workspace.path("Tajne/Hesla.md")], variables: password).code == 0)
        let result = await n62(["unlock", workspace.path("Tajne/Hesla.md.n62lock")])
        #expect(result.code == 1)
        #expect(result.err.contains(PasswordSource.variable))
        #expect(!workspace.exists("Tajne/Hesla.md"))
    }

    @Test func damagedLockedFilesAreRejectedBeforeAskingForAPassword() async throws {
        #expect(await n62(["lock", workspace.path("Tajne/Hesla.md")], variables: password).code == 0)
        let good = try workspace.read("Tajne/Hesla.md.n62lock")
        let lines = good.split(separator: "\n", omittingEmptySubsequences: false)

        let damaged: [(String, String)] = [
            ("not a locked file", "just some text\n"),
            ("empty", ""),
            ("truncated", String(good.prefix(good.count / 2))),
            ("header only", "N62LOCK 1\n"),
            ("future version", good.replacingOccurrences(of: "N62LOCK 1", with: "N62LOCK 2")),
            ("broken metadata", "N62LOCK 1\n{not json}\n\(lines[2])\n"),
        ]
        for (name, content) in damaged {
            try workspace.write("Tajne/Zle.md.n62lock", content)
            // No password given: the file must be rejected before one is needed.
            let result = await n62(["unlock", workspace.path("Tajne/Zle.md.n62lock")])
            #expect(result.code == 1, "\(name)")
            #expect(result.err.hasPrefix("n62: error:"), "\(name)")
            #expect(!result.err.contains(PasswordSource.variable), "\(name): \(result.err)")
            #expect(!workspace.exists("Tajne/Zle.md"), "\(name)")
        }
    }

    @Test func aModifiedCiphertextFailsAuthentication() async throws {
        #expect(await n62(["lock", workspace.path("Tajne/Hesla.md")], variables: password).code == 0)
        let good = try workspace.read("Tajne/Hesla.md.n62lock")
        var lines = good.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var body = Array(lines[2])
        body[4] = body[4] == "A" ? "B" : "A"
        lines[2] = String(body)
        try workspace.write("Tajne/Hesla.md.n62lock", lines.joined(separator: "\n"))
        let result = await n62(["unlock", workspace.path("Tajne/Hesla.md.n62lock")], variables: password)
        #expect(result.code == 1)
        #expect(result.err.hasPrefix("n62: error:"))
        #expect(!workspace.exists("Tajne/Hesla.md"))
    }

    @Test func damagedKeyFilesAreReported() async throws {
        #expect(await n62(["lock", workspace.path("Tajne/Hesla.md")], variables: password).code == 0)
        try workspace.write(".note62/locked.json", "{}")
        let result = await n62(["unlock", workspace.path("Tajne/Hesla.md.n62lock")], variables: password)
        #expect(result.code == 1)
        #expect(result.err.hasPrefix("n62: error:"))
    }

    @Test func unlockWithoutKeysInTheVaultFails() async throws {
        try workspace.write("Tajne/Cizi.md.n62lock", "N62LOCK 1\n{}\nAAAA\n")
        let result = await n62(["unlock", workspace.path("Tajne/Cizi.md.n62lock")], variables: password)
        #expect(result.code == 1)
    }

    @Test func keepLeavesTheInputFile() async throws {
        let lock = await n62(["lock", workspace.path("Tajne/Hesla.md"), "--keep"], variables: password)
        #expect(lock.code == 0)
        #expect(workspace.exists("Tajne/Hesla.md") && workspace.exists("Tajne/Hesla.md.n62lock"))
        try FileManager.default.removeItem(atPath: workspace.path("Tajne/Hesla.md"))
        let unlock = await n62(["unlock", workspace.path("Tajne/Hesla.md.n62lock"), "--keep"], variables: password)
        #expect(unlock.code == 0)
        #expect(workspace.exists("Tajne/Hesla.md") && workspace.exists("Tajne/Hesla.md.n62lock"))
    }

    @Test func refusesToOverwriteOrToLockTwice() async throws {
        #expect(await n62(["lock", workspace.path("Tajne/Hesla.md"), "--keep"], variables: password).code == 0)
        let again = await n62(["lock", workspace.path("Tajne/Hesla.md")], variables: password)
        #expect(again.code == 1)
        #expect(again.err.contains("already exists"))
        let lockedAgain = await n62(["lock", workspace.path("Tajne/Hesla.md.n62lock")], variables: password)
        #expect(lockedAgain.code == 1)
        let unlock = await n62(["unlock", workspace.path("Tajne/Hesla.md.n62lock")], variables: password)
        #expect(unlock.code == 1)  // Hesla.md exists
        #expect(unlock.err.contains("already exists"))
    }

    @Test func badInputFiles() async throws {
        let missing = await n62(["lock", workspace.path("Tajne/Neni.md")], variables: password)
        #expect(missing.code == 1)
        #expect(missing.err.contains("not found"))
        let folder = await n62(["lock", workspace.path("Tajne")], variables: password)
        #expect(folder.code == 1)
        let notLocked = await n62(["unlock", workspace.path("Tajne/Hesla.md")], variables: password)
        #expect(notLocked.code == 1)
        #expect(notLocked.err.contains(".n62lock"))
        #expect(await n62(["lock"]).code == 2)
        #expect(!workspace.exists(".note62/locked.json"))
    }

    @Test func aFileOutsideAnyVaultNeedsTheVaultOption() async throws {
        let loose = workspace.base.appendingPathComponent("loose.md")
        try Data("volny soubor\n".utf8).write(to: loose)
        let result = await n62(["lock", loose.path], variables: password)
        #expect(result.code == 1)
        #expect(result.err.contains("--vault"))
        #expect(FileManager.default.fileExists(atPath: loose.path))

        let withVault = await n62(["lock", loose.path, "--vault", workspace.vaultPath], variables: password)
        #expect(withVault.code == 0, "\(withVault.err)")
        let unlock = await n62(
            ["unlock", loose.path + ".n62lock", "--vault", workspace.vaultPath], variables: password)
        #expect(unlock.code == 0, "\(unlock.err)")
        #expect(try String(contentsOf: loose, encoding: .utf8) == "volny soubor\n")
    }

    @Test func jsonOutputHasTheDocumentedSchema() async throws {
        let lock = try await n62(["lock", workspace.path("Tajne/Hesla.md"), "--json"], variables: password).json()
        #expect(
            Set(lock.keys) == [
                "schemaVersion", "command", "source", "output", "kid", "fingerprint", "keysCreated", "keptSource",
            ])
        #expect(lock["command"] as? String == "lock")
        #expect(lock["keysCreated"] as? Bool == true)
        #expect((lock["output"] as? String)?.hasSuffix("Hesla.md.n62lock") == true)
        let unlock = try await n62(["unlock", workspace.path("Tajne/Hesla.md.n62lock"), "--json"], variables: password)
            .json()
        #expect(Set(unlock.keys) == ["schemaVersion", "command", "source", "output", "kid", "keptSource"])
        #expect(unlock["kid"] as? String == lock["kid"] as? String)
        #expect((unlock["output"] as? String)?.hasSuffix("Hesla.md") == true)
    }

    @Test func lockedNotesDoNotBreakIndexing() async throws {
        #expect(await n62(["lock", workspace.path("Tajne/Hesla.md")], variables: password).code == 0)
        let result = await n62(["index", workspace.vaultPath, "--json"] + workspace.indexArguments)
        #expect(result.code == 0, "\(result.err)")
        let search = await n62(["search", workspace.vaultPath, "tajneheslo123"] + workspace.indexArguments)
        #expect(search.out.isEmpty)  // the content of a locked note is not indexed
    }

    // MARK: Index, races, safety

    @Test func lockRemovesTheNoteFromAnExistingIndex() async throws {
        let index = workspace.indexArguments
        let before = try await n62(["index", workspace.vaultPath, "--json"] + index).json()
        let notes = try #require((before["stats"] as? [String: Any])?["notes"] as? Int)
        let found = await n62(["search", workspace.vaultPath, "tajneheslo123", "--no-sync"] + index)
        #expect(found.out.contains("Tajne/Hesla.md"))

        let lock = await n62(["lock", workspace.path("Tajne/Hesla.md")] + index, variables: password)
        #expect(lock.code == 0, "\(lock.err)")

        // Without scanning (`--no-sync`): the index itself must no longer hold the text.
        let after = await n62(["search", workspace.vaultPath, "tajneheslo123", "--no-sync"] + index)
        #expect(after.code == 0 && after.out.isEmpty)
        let title = await n62(["search", workspace.vaultPath, "Hesla", "--no-sync", "--json"] + index)
        let hits = try #require(try title.json()["hits"] as? [[String: Any]])
        #expect(!hits.contains { ($0["path"] as? String)?.hasPrefix("Tajne/") == true })
        let stats = try await n62(["index", workspace.vaultPath, "--json"] + index).json()
        #expect((stats["stats"] as? [String: Any])?["notes"] as? Int == notes - 1)  // the locked file is no note
    }

    @Test func lockThroughASymbolicLinkToTheVaultStillCleansTheIndex() async throws {
        let index = workspace.indexArguments
        _ = await n62(["index", workspace.vaultPath, "--json"] + index)
        let found = await n62(["search", workspace.vaultPath, "tajneheslo123", "--no-sync"] + index)
        #expect(found.out.contains("Tajne/Hesla.md"))

        let linkFolder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: linkFolder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: linkFolder) }
        let link = linkFolder.appendingPathComponent("v")
        try FileManager.default.createSymbolicLink(
            at: link, withDestinationURL: URL(fileURLWithPath: workspace.vaultPath))

        let lock = await n62(["lock", link.path + "/Tajne/Hesla.md"] + index, variables: password)
        #expect(lock.code == 0, "\(lock.err)")
        let after = await n62(["search", workspace.vaultPath, "tajneheslo123", "--no-sync"] + index)
        #expect(after.code == 0 && after.out.isEmpty)
    }

    /// Regression test: a link in a parent folder was already handled before the fix (the standardized path
    /// resolves it), this keeps it that way.
    @Test func lockThroughALinkedParentFolderStillCleansTheIndex() async throws {
        let index = workspace.indexArguments
        _ = await n62(["index", workspace.vaultPath, "--json"] + index)
        let linkFolder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: linkFolder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: linkFolder) }
        let parent = linkFolder.appendingPathComponent("p")
        try FileManager.default.createSymbolicLink(
            at: parent, withDestinationURL: URL(fileURLWithPath: workspace.vaultPath).deletingLastPathComponent())
        let vaultName = URL(fileURLWithPath: workspace.vaultPath).lastPathComponent

        let lock = await n62(["lock", parent.path + "/\(vaultName)/Tajne/Hesla.md"] + index, variables: password)
        #expect(lock.code == 0, "\(lock.err)")
        let after = await n62(["search", workspace.vaultPath, "tajneheslo123", "--no-sync"] + index)
        #expect(after.code == 0 && after.out.isEmpty)
    }

    @Test func lockOfAFileOutsideTheVaultSkipsTheIndexWithoutAnError() async throws {
        let index = workspace.indexArguments
        _ = await n62(["index", workspace.vaultPath, "--json"] + index)
        // The note lies outside the vault that holds the keys: the index of the vault cannot contain it.
        let outside = try Workspace()
        try outside.write("X.md", "tajneheslo123\n")
        let lock = await n62(
            ["lock", outside.path("X.md"), "--vault", workspace.vaultPath] + index, variables: password)
        #expect(lock.code == 0, "\(lock.err)")
        #expect(!outside.exists("X.md") && outside.exists("X.md.n62lock"))
        // The notes of the vault stay indexed.
        let found = await n62(["search", workspace.vaultPath, "tajneheslo123", "--no-sync"] + index)
        #expect(found.out.contains("Tajne/Hesla.md"))
    }

    @Test func lockWithoutAnIndexDoesNotCreateOne() async throws {
        let lock = await n62(
            ["lock", workspace.path("Tajne/Hesla.md")] + workspace.indexArguments, variables: password)
        #expect(lock.code == 0)
        #expect(!FileManager.default.fileExists(atPath: workspace.indexDirectory.path))
    }

    @Test func lockNeverReplacesADestinationCreatedWhilePromptingForThePassword() async throws {
        let target = workspace.path("Tajne/Hesla.md.n62lock")
        let result = await n62(
            ["lock", workspace.path("Tajne/Hesla.md")], secrets: [secret],
            whilePrompting: {
                try? Data("cizi soubor\n".utf8).write(to: URL(fileURLWithPath: target))
            })
        #expect(result.code == 1)
        #expect(result.err.contains("already exists"))
        #expect(try workspace.read("Tajne/Hesla.md.n62lock") == "cizi soubor\n")
        #expect(workspace.exists("Tajne/Hesla.md"))  // the original stays
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: workspace.path("Tajne"))
        #expect(!leftovers.contains { $0.contains(".n62tmp-") })
    }

    @Test func unlockNeverReplacesADestinationCreatedWhilePromptingForThePassword() async throws {
        #expect(await n62(["lock", workspace.path("Tajne/Hesla.md")], variables: password).code == 0)
        let target = workspace.path("Tajne/Hesla.md")
        let result = await n62(
            ["unlock", workspace.path("Tajne/Hesla.md.n62lock")], secrets: [secret],
            whilePrompting: {
                try? Data("moje nove\n".utf8).write(to: URL(fileURLWithPath: target))
            })
        #expect(result.code == 1)
        #expect(result.err.contains("already exists"))
        #expect(try workspace.read("Tajne/Hesla.md") == "moje nove\n")
        #expect(workspace.exists("Tajne/Hesla.md.n62lock"))
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: workspace.path("Tajne"))
        #expect(!leftovers.contains { $0.contains(".n62tmp-") })
    }

    @Test func concurrentLocksOfOneFileNeverLoseTheNote() async throws {
        let original = try workspace.read("Tajne/Hesla.md")
        try workspace.write("Tajne/Jina.md", "jina\n")
        #expect(await n62(["lock", workspace.path("Tajne/Jina.md")], variables: password).code == 0)  // keys exist
        let path = workspace.path("Tajne/Hesla.md")
        let codes = await withTaskGroup(of: Int32.self) { group in
            for _ in 0..<6 { group.addTask { await n62(["lock", path, "--keep"]).code } }
            var all: [Int32] = []
            for await code in group { all.append(code) }
            return all
        }
        #expect(codes.filter { $0 == 0 }.count == 1, "\(codes)")  // exactly one publishes, the rest see it exists
        let unlock = await n62(
            ["unlock", path + ".n62lock", "--keep", "--vault", workspace.vaultPath], variables: password)
        #expect(unlock.code == 1)  // Hesla.md still exists (--keep)
        try FileManager.default.removeItem(atPath: path)
        let again = await n62(["unlock", path + ".n62lock"], variables: password)
        #expect(again.code == 0, "\(again.err)")
        #expect(try workspace.read("Tajne/Hesla.md") == original)
    }

    @Test func errorsNeverContainTheNoteOrThePassword() async throws {
        #expect(await n62(["lock", workspace.path("Tajne/Hesla.md")], variables: password).code == 0)
        let wrong = await n62(
            ["unlock", workspace.path("Tajne/Hesla.md.n62lock")], variables: [PasswordSource.variable: "spatneheslo99"])
        try workspace.write("Tajne/Zle.md.n62lock", "N62LOCK 1\ntajneheslo123\n")
        let damaged = await n62(["unlock", workspace.path("Tajne/Zle.md.n62lock")], variables: password)
        for result in [wrong, damaged] {
            #expect(result.code == 1)
            for text in [result.err, result.out] {
                #expect(!text.contains("tajneheslo123") && !text.contains("spatneheslo99") && !text.contains(secret))
            }
        }
    }

    @Test func concurrentFirstLocksCreateOneKeyPair() async throws {
        let names = (0..<6).map { "Tajne/N\($0).md" }
        for name in names { try workspace.write(name, "poznamka \(name)\n") }
        let paths = names.map { workspace.path($0) }
        let variables = password
        let codes = await withTaskGroup(of: Int32.self) { group in
            for path in paths { group.addTask { await n62(["lock", path], variables: variables).code } }
            var all: [Int32] = []
            for await code in group { all.append(code) }
            return all
        }
        #expect(codes.allSatisfy { $0 == 0 }, "\(codes)")
        let keys = try FileManager.default.contentsOfDirectory(atPath: workspace.path(".note62/lock-keys"))
        #expect(keys.filter { $0.hasSuffix(".json") }.count == 1)
        for (name, path) in zip(names, paths) {
            let unlock = await n62(["unlock", path + ".n62lock"], variables: password)
            #expect(unlock.code == 0, "\(name): \(unlock.err)")
            #expect(try workspace.read(name) == "poznamka \(name)\n")
        }
    }

    @Test func longNoteNamesLockAndUnlock() async throws {
        let name = "Tajne/" + String(repeating: "a", count: 210) + ".md"
        try workspace.write(name, "dlouhy nazev\n")
        let lock = await n62(["lock", workspace.path(name)], variables: password)
        #expect(lock.code == 0, "\(lock.err)")
        let unlock = await n62(["unlock", workspace.path(name) + ".n62lock"], variables: password)
        #expect(unlock.code == 0, "\(unlock.err)")
        #expect(try workspace.read(name) == "dlouhy nazev\n")
    }

    @Test func orphanKeysAreRefusedBeforeAskingForAPassword() async throws {
        let first = await n62(["lock", workspace.path("Tajne/Hesla.md"), "--keep"], variables: password)
        #expect(first.code == 0, "\(first.err)")
        try FileManager.default.removeItem(atPath: workspace.path(".note62/locked.json"))
        try workspace.write("Tajne/Druha.md", "dalsi\n")
        let second = await n62(["lock", workspace.path("Tajne/Druha.md")], secrets: [secret], interactive: true)
        #expect(second.code != 0)
        #expect(second.err.contains("refusing to create a new pair"), "\(second.err)")
        #expect(second.prompts.isEmpty)
    }

    @Test func lockKeepsASourceThatChangedWhilePrompting() async throws {
        let source = workspace.path("Tajne/Hesla.md")
        let result = await n62(
            ["lock", source], secrets: [secret],
            whilePrompting: { try? Data("zmeneno synchronizaci\n".utf8).write(to: URL(fileURLWithPath: source)) })
        #expect(result.code == 1)
        #expect(result.err.contains("changed while"))
        #expect(try workspace.read("Tajne/Hesla.md") == "zmeneno synchronizaci\n")
        #expect(workspace.exists("Tajne/Hesla.md.n62lock"))
    }

    @Test func unlockKeepsALockedFileThatChangedWhilePrompting() async throws {
        #expect(await n62(["lock", workspace.path("Tajne/Hesla.md")], variables: password).code == 0)
        let locked = workspace.path("Tajne/Hesla.md.n62lock")
        let original = try workspace.read("Tajne/Hesla.md.n62lock")
        let result = await n62(
            ["unlock", locked], secrets: [secret],
            whilePrompting: { try? Data((original + "\n").utf8).write(to: URL(fileURLWithPath: locked)) })
        #expect(result.code == 1)
        #expect(result.err.contains("changed while"))
        #expect(workspace.exists("Tajne/Hesla.md.n62lock"))
        #expect(workspace.exists("Tajne/Hesla.md"))
    }

    @Test func lockAndUnlockRefuseASymbolicLink() async throws {
        let link = workspace.path("Tajne/Alias.md")
        try FileManager.default.createSymbolicLink(
            atPath: link, withDestinationPath: workspace.path("Tajne/Hesla.md"))
        let result = await n62(["lock", link], variables: password)
        #expect(result.code == 1)
        #expect(result.err.contains("symbolic link"))
        #expect(!workspace.exists("Tajne/Alias.md.n62lock"))
        #expect(try workspace.read("Tajne/Hesla.md").contains("tajneheslo123"))

        let lockedLink = workspace.path("Tajne/Odkaz.md.n62lock")
        try FileManager.default.createSymbolicLink(atPath: lockedLink, withDestinationPath: "Hesla.md")
        let unlock = await n62(["unlock", lockedLink], variables: password)
        #expect(unlock.code == 1)
        #expect(unlock.err.contains("symbolic link"))
    }
}
