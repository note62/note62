import Foundation
import Testing

@testable import GitKit

@Suite("GitKit: reading a repository")
struct GitKitTests {
    private func open(_ url: URL) async throws -> any GitStateReading {
        try #require(await LibGit2Locator().repository(forVault: url))
    }

    // MARK: - Finding the repository

    @Test func folderWithoutRepositoryHasNone() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("gitkit-none-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        // A temporary folder lies in no repository; if the machine's temp folder did, the test could not say anything.
        let found = await LibGit2Locator().repository(forVault: folder)
        #expect(found == nil)
    }

    @Test func vaultAtRootAndVaultInSubfolderShareTheRepository() async throws {
        let repo = try TestRepository()
        try repo.commit(["Vault/a.md": "a\n", "root.md": "r\n"], message: "first")
        let atRoot = try await open(repo.root)
        let inSubfolder = try await open(repo.root.appendingPathComponent("Vault"))
        #expect(atRoot.repositoryRoot == inSubfolder.repositoryRoot)
        #expect(atRoot.repositoryRoot.path == repo.root.path)
    }

    @Test func symlinkedVaultPathIsResolved() async throws {
        let repo = try TestRepository()
        try repo.commit(["Vault/a.md": "a\n"], message: "first")
        let link = FileManager.default.temporaryDirectory.appendingPathComponent("gitkit-link-\(UUID().uuidString)")
        try FileManager.default.createSymbolicLink(
            at: link, withDestinationURL: repo.root.appendingPathComponent("Vault"))
        defer { try? FileManager.default.removeItem(at: link) }
        let reader = try await open(link)
        try repo.write("Vault/a.md", "changed\n")
        #expect(try await reader.status() == [GitFileStatus(path: "a.md", state: .modified)])
    }

    // MARK: - HEAD

    @Test func headIsTheBranch() async throws {
        let repo = try TestRepository(branch: "feature/x")
        try repo.commit(["a.md": "a\n"], message: "first")
        #expect(try await open(repo.root).head() == .branch("feature/x"))
    }

    @Test func headOfRepositoryWithoutCommitIsUnborn() async throws {
        let repo = try TestRepository(branch: "trunk")
        #expect(try await open(repo.root).head() == .unborn(branch: "trunk"))
    }

    @Test func detachedHeadHasTheCommit() async throws {
        let repo = try TestRepository()
        let first = try repo.commit(["a.md": "a\n"], message: "first")
        try repo.commit(["a.md": "b\n"], message: "second")
        try repo.detachHead(at: first)
        #expect(try await open(repo.root).head() == .detached(commit: first))
    }

    // MARK: - Status

    @Test func cleanRepositoryHasNoChanges() async throws {
        let repo = try TestRepository()
        try repo.commit(["a.md": "a\n"], message: "first")
        #expect(try await open(repo.root).status().isEmpty)
    }

    @Test func statusClassifiesFiles() async throws {
        let repo = try TestRepository()
        try repo.commit(
            ["keep.md": "k\n", "edit.md": "e\n", "gone.md": "g\n", "staged-gone.md": "s\n", "conf.md": "c\n"],
            message: "first")
        try repo.write("edit.md", "changed\n")
        try repo.write("new.md", "n\n")  // untracked
        try repo.write("staged-new.md", "n\n")
        try repo.stage(["staged-new.md"])
        try repo.delete("gone.md")  // deleted in the work tree only
        try repo.remove(["staged-gone.md"])  // deleted in the index
        try repo.makeConflict("conf.md")

        let status = try await open(repo.root).status()
        let byPath = Dictionary(uniqueKeysWithValues: status.map { ($0.path, $0.state) })
        #expect(byPath["edit.md"] == .modified)
        #expect(byPath["new.md"] == .added)
        #expect(byPath["staged-new.md"] == .added)
        #expect(byPath["gone.md"] == .deleted)
        #expect(byPath["staged-gone.md"] == .deleted)
        #expect(byPath["conf.md"] == .conflicted)
        #expect(byPath["keep.md"] == nil)
        #expect(status.count == 6)
    }

    @Test func stagedEditCountsAsModified() async throws {
        let repo = try TestRepository()
        try repo.commit(["a.md": "a\n"], message: "first")
        try repo.write("a.md", "b\n")
        try repo.stage(["a.md"])
        #expect(try await open(repo.root).status() == [GitFileStatus(path: "a.md", state: .modified)])
    }

    @Test func newFilesInNewFoldersAreListedFileByFile() async throws {
        let repo = try TestRepository()
        try repo.commit(["a.md": "a\n"], message: "first")
        try repo.write("deep/er/one.md", "1\n")
        try repo.write("deep/two.md", "2\n")
        let paths = try await open(repo.root).status().map(\.path).sorted()
        #expect(paths == ["deep/er/one.md", "deep/two.md"])
    }

    @Test func ignoredFilesAreNotListed() async throws {
        let repo = try TestRepository()
        try repo.commit([".gitignore": "ignored/\n*.tmp\n"], message: "first")
        try repo.write("ignored/x.md", "x\n")
        try repo.write("scratch.tmp", "x\n")
        try repo.write("shown.md", "x\n")
        #expect(try await open(repo.root).status() == [GitFileStatus(path: "shown.md", state: .added)])
    }

    @Test func statusIsRelativeToTheVaultAndLeavesOtherFoldersOut() async throws {
        let repo = try TestRepository()
        try repo.commit(
            ["Vault/a.md": "a\n", "Vault/sub/b.md": "b\n", "Other/c.md": "c\n", "Vaultish/d.md": "d\n"],
            message: "first")
        try repo.write("Vault/a.md", "changed\n")
        try repo.write("Vault/sub/new.md", "n\n")
        try repo.write("Other/c.md", "changed\n")
        try repo.write("Vaultish/d.md", "changed\n")  // a folder whose name merely starts like the vault's
        try repo.write("top.md", "t\n")

        let status = try await open(repo.root.appendingPathComponent("Vault")).status()
        #expect(
            Set(status) == [
                GitFileStatus(path: "a.md", state: .modified), GitFileStatus(path: "sub/new.md", state: .added),
            ])
    }

    @Test func vaultFolderNameIsNotAPattern() async throws {
        let repo = try TestRepository()
        try repo.commit(["V[1]/a.md": "a\n", "V1/b.md": "b\n"], message: "first")
        try repo.write("V[1]/a.md", "changed\n")
        try repo.write("V1/b.md", "changed\n")
        #expect(
            try await open(repo.root.appendingPathComponent("V[1]")).status() == [
                GitFileStatus(path: "a.md", state: .modified)
            ])
    }

    @Test func nonAsciiNamesSurvive() async throws {
        let repo = try TestRepository()
        try repo.commit(["Poznámky/čeština.md": "a\n"], message: "první")
        try repo.write("Poznámky/čeština.md", "změna\n")
        let status = try await open(repo.root.appendingPathComponent("Poznámky")).status()
        #expect(status.map(\.state) == [.modified])
        #expect(status.first?.path.precomposedStringWithCanonicalMapping == "čeština.md")
    }

    @Test func pathsInAnotherUnicodeFormStillFindTheFile() async throws {
        let repo = try TestRepository()
        let stored = "Poznámky/čeština.md".precomposedStringWithCanonicalMapping
        let typed = "Poznámky/čeština.md".decomposedStringWithCanonicalMapping
        #expect(stored.utf8.count != typed.utf8.count)  // really two byte spellings of one name
        let first = try repo.commit([stored: "a\n"], message: "první")
        try repo.commit([stored: "b\n"], message: "druhá")
        let reader = try await open(repo.root)

        #expect(try await reader.contents(of: typed, at: .head) == Data("b\n".utf8))
        #expect(try await reader.contents(of: typed, at: .commit(first)) == Data("a\n".utf8))
        #expect(try await reader.history(of: typed, limit: 5).count == 2)
        // The vault folder in the decomposed form, the stored tree precomposed.
        let vault = try await open(repo.root.appendingPathComponent("Poznámky".decomposedStringWithCanonicalMapping))
        #expect(try await vault.history(of: "čeština.md".decomposedStringWithCanonicalMapping, limit: 5).count == 2)
    }

    @Test func statusDoesNotWriteToTheRepository() async throws {
        let repo = try TestRepository()
        try repo.commit(["a.md": "a\n"], message: "first")
        // Touch the file (same content, new time): a status that refreshed the index would rewrite `.git/index`.
        try repo.write("a.md", "a\n")
        let index = repo.root.appendingPathComponent(".git/index")
        let before = try Data(contentsOf: index)
        let modified = try FileManager.default.attributesOfItem(atPath: index.path)[.modificationDate] as? Date
        _ = try await open(repo.root).status()
        #expect(try Data(contentsOf: index) == before)
        #expect(try FileManager.default.attributesOfItem(atPath: index.path)[.modificationDate] as? Date == modified)
    }

    @Test func thousandsOfFilesAreReadOffTheCallerAndQuickly() async throws {
        let repo = try TestRepository()
        var files: [String: String] = [:]
        for folder in 0..<20 {
            for file in 0..<250 { files["f\(folder)/n\(file).md"] = "# \(folder)/\(file)\n" }
        }
        try repo.commit(files, message: "many")
        for folder in 0..<20 { try repo.write("f\(folder)/n0.md", "changed\n") }
        for file in 0..<500 { try repo.write("fresh/\(file).md", "new\n") }

        let reader = try await open(repo.root)
        let clock = ContinuousClock()
        let start = clock.now
        let status = try await reader.status()
        let elapsed = clock.now - start
        #expect(status.count == 520)
        #expect(status.filter { $0.state == .modified }.count == 20)
        #expect(elapsed < .seconds(10))
    }

    @Test @MainActor func statusDoesNotBlockTheMainThread() async throws {
        let repo = try TestRepository()
        var files: [String: String] = [:]
        for file in 0..<2000 { files["n\(file).md"] = "x\(file)\n" }
        try repo.commit(files, message: "many")
        for file in 0..<2000 { try repo.write("n\(file).md", "changed\(file)\n") }
        let reader = try await open(repo.root)

        // Called from the main actor: its ticker keeps running while the status is read in the background.
        let ticks = Task { @MainActor in
            var count = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(5))
                count += 1
            }
            return count
        }
        let status = try await reader.status()
        ticks.cancel()
        #expect(status.count == 2000)
        #expect(await ticks.value >= 1)
    }

    // MARK: - History

    @Test func historyListsOnlyCommitsThatChangedTheFile() async throws {
        let repo = try TestRepository()
        let base = 1_700_000_000.0
        let c1 = try repo.commit(
            ["a.md": "v1\n", "b.md": "b\n"], message: "add a\n\nbody line", at: Date(timeIntervalSince1970: base))
        try repo.commit(["b.md": "b2\n"], message: "only b", author: "Bob", at: Date(timeIntervalSince1970: base + 10))
        let c3 = try repo.commit(
            ["a.md": "v2\n"], message: "edit a", author: "Bob", at: Date(timeIntervalSince1970: base + 20))

        let history = try await open(repo.root).history(of: "a.md", limit: 10)
        #expect(history.map(\.id) == [c3, c1])
        #expect(history[0].summary == "edit a")
        #expect(history[0].authorName == "Bob")
        #expect(history[0].authorEmail == "ada@example.com")
        #expect(history[0].date == Date(timeIntervalSince1970: base + 20))
        #expect(history[1].summary == "add a")
        #expect(history[1].message == "add a\n\nbody line")
    }

    @Test func historyRespectsLimitAndVaultPrefix() async throws {
        let repo = try TestRepository()
        for index in 0..<5 {
            try repo.commit(
                ["Vault/a.md": "v\(index)\n"], message: "edit \(index)",
                at: Date(timeIntervalSince1970: 1_700_000_000 + Double(index)))
        }
        let reader = try await open(repo.root.appendingPathComponent("Vault"))
        let history = try await reader.history(of: "a.md", limit: 3)
        #expect(history.map(\.summary) == ["edit 4", "edit 3", "edit 2"])
        #expect(try await reader.history(of: "a.md", limit: 0).isEmpty)
    }

    @Test func historyOfUnknownFileAndUnbornRepositoryIsEmpty() async throws {
        let repo = try TestRepository()
        #expect(try await open(repo.root).history(of: "a.md", limit: 5).isEmpty)
        try repo.commit(["a.md": "a\n"], message: "first")
        #expect(try await open(repo.root).history(of: "nope.md", limit: 5).isEmpty)
    }

    @Test func historySkipsCommitsThatLeaveTheFileAlone() async throws {
        let repo = try TestRepository()
        let c1 = try repo.commit(["a.md": "one\n"], message: "one")
        try repo.commit(["b.md": "x\n"], message: "unrelated")
        let c3 = try repo.commit(["a.md": "two\n"], message: "two")
        let history = try await open(repo.root).history(of: "a.md", limit: 10)
        #expect(history.map(\.id) == [c3, c1])
    }

    /// base, then a side commit from base that changes a.md, a main commit that touches only b.md, and their merge.
    private func mergedRepository(mergedA: String) throws -> (TestRepository, [String: String]) {
        let repo = try TestRepository()
        let start = 1_700_000_000.0
        let base = try repo.commit(
            ["a.md": "base\n", "b.md": "b\n"], message: "base", at: Date(timeIntervalSince1970: start))
        let side = try repo.commit(
            ["a.md": "side\n"], message: "side", at: Date(timeIntervalSince1970: start + 1), parents: [base],
            movingHead: false)
        let main = try repo.commit(
            ["a.md": "base\n", "b.md": "b2\n"], message: "main", at: Date(timeIntervalSince1970: start + 2))
        let merge = try repo.commit(
            ["a.md": mergedA], message: "merge", at: Date(timeIntervalSince1970: start + 3), parents: [main, side])
        return (repo, ["base": base, "side": side, "main": main, "merge": merge])
    }

    @Test func historyLeavesOutAMergeThatTookOneSide() async throws {
        let (repo, ids) = try mergedRepository(mergedA: "side\n")
        let history = try await open(repo.root).history(of: "a.md", limit: 10)
        // The merge has the same a.md as its side parent, so it did not change the file.
        #expect(history.map(\.id) == [ids["side"]!, ids["base"]!])
    }

    @Test func historyKeepsAMergeThatEditedTheFile() async throws {
        let (repo, ids) = try mergedRepository(mergedA: "resolved by hand\n")
        let history = try await open(repo.root).history(of: "a.md", limit: 10)
        #expect(history.map(\.id) == [ids["merge"]!, ids["side"]!, ids["base"]!])
    }

    @Test func historyOfAFileOnlyTheMainLineChangedIgnoresTheMerge() async throws {
        let (repo, ids) = try mergedRepository(mergedA: "side\n")
        let history = try await open(repo.root).history(of: "b.md", limit: 10)
        #expect(history.map(\.id) == [ids["main"]!, ids["base"]!])
    }

    @Test func historyShowsDeletionNotAsAVersion() async throws {
        let repo = try TestRepository()
        let c1 = try repo.commit(["a.md": "one\n"], message: "one")
        try repo.commit(removing: ["a.md"], message: "delete")
        let reader = try await open(repo.root)
        // Gone from HEAD: no versions of the file reachable as a change that brought it in, except its own commit.
        #expect(try await reader.history(of: "a.md", limit: 10).map(\.id) == [c1])
    }

    @Test func pathsThatLeaveTheVaultAreRejected() async throws {
        let repo = try TestRepository()
        try repo.commit(["a.md": "a\n"], message: "first")
        let reader = try await open(repo.root)
        await #expect(throws: GitError.self) { try await reader.history(of: "../x.md", limit: 1) }
        await #expect(throws: GitError.self) { try await reader.contents(of: "a/../../x.md", at: .head) }
        await #expect(throws: GitError.self) { try await reader.contents(of: "", at: .head) }
    }

    // MARK: - Contents

    @Test func contentsAtHeadAndAtCommit() async throws {
        let repo = try TestRepository()
        let c1 = try repo.commit(["Vault/a.md": "one\n"], message: "one")
        try repo.commit(["Vault/a.md": "two\n"], message: "two")
        try repo.write("Vault/a.md", "work tree\n")
        let reader = try await open(repo.root.appendingPathComponent("Vault"))

        #expect(try await reader.contents(of: "a.md", at: .head) == Data("two\n".utf8))
        #expect(try await reader.contents(of: "a.md", at: .commit(c1)) == Data("one\n".utf8))
        #expect(try await reader.contents(of: "a.md", at: .commit(String(c1.prefix(8)))) == Data("one\n".utf8))
    }

    @Test func contentsOfMissingThingsIsNil() async throws {
        let repo = try TestRepository()
        let reader = try await open(repo.root)
        #expect(try await reader.contents(of: "a.md", at: .head) == nil)  // no commit yet
        let c1 = try repo.commit(["dir/a.md": "a\n"], message: "first")
        let c2 = try repo.commit(["b.md": "b\n"], message: "second")
        #expect(try await reader.contents(of: "new.md", at: .head) == nil)
        #expect(try await reader.contents(of: "dir", at: .head) == nil)  // a folder is not a file
        #expect(try await reader.contents(of: "b.md", at: .commit(c1)) == nil)  // not there yet
        #expect(try await reader.contents(of: "b.md", at: .commit(c2)) == Data("b\n".utf8))
    }

    @Test func contentsKeepsBytesAsStored() async throws {
        let repo = try TestRepository()
        let bytes = Data([0x61, 0x0D, 0x0A, 0xFF, 0x00, 0x62])
        try repo.writeData("bin.md", bytes)
        try repo.stage(["bin.md"])
        try repo.commit(message: "bytes")
        #expect(try await open(repo.root).contents(of: "bin.md", at: .head) == bytes)
    }

    @Test func contentsRejectsBadRevisionsAndBigFiles() async throws {
        let repo = try TestRepository()
        try repo.commit(["a.md": String(repeating: "x", count: 100)], message: "first")
        let reader = try await open(repo.root)
        for bad in ["HEAD~1", "main", "zzzz", "abc", "", String(repeating: "a", count: 41)] {
            await #expect(throws: GitError.invalidArgument("revision: \(bad)")) {
                try await reader.contents(of: "a.md", at: .commit(bad))
            }
        }
        await #expect(throws: GitError.tooLarge(bytes: 100)) {
            try await reader.contents(of: "a.md", at: .head, maxBytes: 99)
        }
        #expect(try await reader.contents(of: "a.md", at: .head, maxBytes: 100)?.count == 100)
    }

    @Test func unknownCommitThrows() async throws {
        let repo = try TestRepository()
        try repo.commit(["a.md": "a\n"], message: "first")
        let reader = try await open(repo.root)
        await #expect(throws: GitError.self) {
            try await reader.contents(of: "a.md", at: .commit("deadbeefdeadbeef"))
        }
    }
}
