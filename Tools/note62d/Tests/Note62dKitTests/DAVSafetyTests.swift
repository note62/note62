import Foundation
import HTTPTypes
import Hummingbird
import HummingbirdTesting
import MCPKit
import Testing
import VaultKit

@testable import Note62dKit

private func send(
    _ client: any TestClientProtocol, _ method: HTTPRequest.Method, _ uri: String, secret: String = writeSecret,
    _ extra: [(HTTPField.Name, String)] = [], body: String? = nil
) async throws -> TestResponse {
    try await client.execute(
        uri: uri, method: method, headers: headers(secret, extra), body: body.map { ByteBuffer(string: $0) }
    ) { $0 }
}

private func exists(_ env: Env, _ path: String) -> Bool {
    FileManager.default.fileExists(atPath: env.root.appendingPathComponent(path).path)
}

struct DAVMoveSafetyTests {
    @Test func aMoveOntoAnAncestorOrDescendantIsRefusedAndDeletesNothing() async throws {
        let env = try await Env()
        try await env.run { client in
            _ = try await send(client, mkcol, "/dav/a/")
            _ = try await send(client, mkcol, "/dav/a/sub/")
            _ = try await send(client, .put, "/dav/a/b.md", body: "b")
            // The default is `Overwrite: T`: the ancestor exists, and it used to be deleted together with the source.
            var response = try await send(client, move, "/dav/a/b.md", [(.destination, "/dav/a")])
            #expect(response.status == .forbidden)
            response = try await send(client, move, "/dav/a/b.md", [(.destination, "/dav/a/"), (.overwrite, "T")])
            #expect(response.status == .forbidden)
            response = try await send(client, move, "/dav/a", [(.destination, "/dav/a/sub/inside")])
            #expect(response.status == .forbidden)
            response = try await send(client, move, "/dav/a", [(.destination, "/dav/a")])
            #expect(response.status == .forbidden)
            response = try await send(client, move, "/dav/a/sub", [(.destination, "/dav/")])
            #expect(response.status == .forbidden)
            #expect(exists(env, "a/b.md") && exists(env, "a/sub"))
        }
    }

    @Test func aRenameThatOnlyChangesTheCaseKeepsTheFile() async throws {
        let env = try await Env()
        try await env.run { client in
            _ = try await send(client, .put, "/dav/case.md", body: "content")
            let response = try await send(client, move, "/dav/case.md", [(.destination, "/dav/CASE.md")])
            #expect([HTTPResponse.Status.created, .noContent].contains(response.status))
            let names = try FileManager.default.contentsOfDirectory(atPath: env.root.path)
            #expect(names.contains("CASE.md") && !names.contains("case.md"))
            #expect(try String(contentsOf: env.root.appendingPathComponent("CASE.md"), encoding: .utf8) == "content")
        }
    }

    @Test func aFileReplacesAFileInOneStepAndAFolderReplacesAFolderWithoutLeavingTheOldOne() async throws {
        let env = try await Env()
        try await env.run { client in
            _ = try await send(client, .put, "/dav/one.md", body: "one")
            _ = try await send(client, .put, "/dav/two.md", body: "two")
            var response = try await send(client, move, "/dav/one.md", [(.destination, "/dav/two.md")])
            #expect(response.status == .noContent)
            #expect(try String(contentsOf: env.root.appendingPathComponent("two.md"), encoding: .utf8) == "one")
            #expect(!exists(env, "one.md"))

            _ = try await send(client, mkcol, "/dav/old/")
            _ = try await send(client, .put, "/dav/old/gone.md", body: "x")
            _ = try await send(client, mkcol, "/dav/new/")
            _ = try await send(client, .put, "/dav/new/kept.md", body: "y")
            response = try await send(client, move, "/dav/new", [(.destination, "/dav/old")])
            #expect(response.status == .noContent)
            #expect(exists(env, "old/kept.md") && !exists(env, "old/gone.md") && !exists(env, "new"))
            let names = try FileManager.default.contentsOfDirectory(atPath: env.root.path)
            #expect(!names.contains { $0.hasPrefix(DAVStore.temporaryPrefix) })

            // A file cannot replace a folder or the other way round.
            _ = try await send(client, .put, "/dav/file.md", body: "f")
            response = try await send(client, move, "/dav/file.md", [(.destination, "/dav/old")])
            #expect(response.status == .conflict)
            #expect(exists(env, "file.md") && exists(env, "old/kept.md"))
        }
    }

    @Test func theDestinationIsDecodedOnce() async throws {
        let env = try await Env()
        try await env.run { client in
            let check1 = try await send(client, .put, "/dav/100%25.md", body: "x")
            #expect(check1.status == .created)
            #expect(exists(env, "100%.md"))
            let response = try await send(
                client, move, "/dav/100%25.md", [(.destination, "http://h.example/dav/50%25.md")])
            #expect(response.status == .created)
            #expect(exists(env, "50%.md") && !exists(env, "50%25.md") && !exists(env, "100%.md"))
            // A name that spells another name once decoded is that other name only if the client sent it that way.
            _ = try await send(client, .put, "/dav/%2541.md", body: "y")
            #expect(exists(env, "%41.md") && !exists(env, "A.md"))
            let both = try await send(client, move, "/dav/%2541.md", [(.destination, "/dav/%252541.md")])
            #expect(both.status == .created)
            #expect(exists(env, "%2541.md"))
        }
    }

    @Test func anEncodedSlashInANameIsRefused() async throws {
        let env = try await Env()
        try await env.run { client in
            let check2 = try await send(client, .put, "/dav/a%2Fb.md", body: "x")
            #expect(check2.status == .badRequest)
            let check3 = try await send(client, .get, "/dav/..%2Fx", secret: readSecret)
            #expect(check3.status == .badRequest)
            _ = try await send(client, .put, "/dav/ok.md", body: "x")
            let response = try await send(client, move, "/dav/ok.md", [(.destination, "/dav/x%2Fy.md")])
            #expect(response.status == .badRequest)
            #expect(exists(env, "ok.md"))
        }
    }
}

struct DAVHiddenFolderTests {
    private func environment() async throws -> Env {
        let env = try await Env { $0.excludedFolders = ["Private", "Work/Private"] }
        try Env.write(env.root, "Work/Private/secret.md", "# secret\n")
        try Env.write(env.root, "Work/plain.md", "# plain\n")
        try Env.write(env.root, "Other/x.md", "# x\n")
        return env
    }

    @Test func aFolderWithAHiddenFolderInItCannotBeDeletedOrMoved() async throws {
        let env = try await environment()
        try await env.run { client in
            var response = try await send(client, .delete, "/dav/Work")
            #expect(response.status == .forbidden)
            response = try await send(client, move, "/dav/Work", [(.destination, "/dav/Work2")])
            #expect(response.status == .forbidden)
            // Neither may it be replaced by a move.
            response = try await send(client, move, "/dav/Other", [(.destination, "/dav/Work")])
            #expect(response.status == .forbidden)
            #expect(exists(env, "Work/Private/secret.md") && !exists(env, "Work2") && exists(env, "Other/x.md"))
            // The visible part can still be handled one file at a time.
            response = try await send(client, .delete, "/dav/Work/plain.md")
            #expect(response.status == .noContent)
        }
    }

    @Test func theHiddenFolderStaysHiddenInsideAVisibleOne() async throws {
        let env = try await environment()
        try await env.run { client in
            let depth1 = headers(readSecret, [(.depth, "1")])
            try await client.execute(uri: "/dav/Work/", method: propfind, headers: depth1) {
                #expect(hrefs($0).contains("/dav/Work/plain.md"))
                #expect(!hrefs($0).contains { $0.contains("Private") })
            }
            let check4 = try await send(client, .get, "/dav/Work/Private/secret.md", secret: readSecret)
            #expect(check4.status == .notFound)
            let check5 = try await send(client, .put, "/dav/Work/Private/new.md", body: "x")
            #expect(check5.status == .forbidden)
            let check6 = try await send(client, .get, "/dav/WORK/private/secret.md", secret: readSecret)
            #expect(check6.status == .notFound)
        }
    }
}

struct DAVConcurrencyAndStreamingTests {
    @Test func ofManyWritesWithTheSameVersionExactlyOneSucceeds() async throws {
        let env = try await Env()
        try await env.run { client in
            let first = try await send(client, .put, "/dav/race.md", body: "start")
            let etag = try #require(first.headers[.eTag])
            let codes = try await withThrowingTaskGroup(of: Int.self) { group in
                for number in 0..<12 {
                    group.addTask {
                        try await send(client, .put, "/dav/race.md", [(.ifMatch, etag)], body: "writer \(number)")
                            .status.code
                    }
                }
                var all: [Int] = []
                for try await code in group { all.append(code) }
                return all
            }
            #expect(codes.filter { $0 == 204 }.count == 1)
            #expect(codes.filter { $0 == 412 }.count == 11)
        }
    }

    @Test func aLargeFileGoesInAndOutIntact() async throws {
        let env = try await Env()
        let text = String(repeating: "Žluťoučký kůň úpěl ďábelské ódy. ", count: 100_000)  // about 3.5 MB
        try await env.run { client in
            let check7 = try await send(client, .put, "/dav/big.md", body: text)
            #expect(check7.status == .created)
            let response = try await send(client, .get, "/dav/big.md", secret: readSecret)
            #expect(response.status == .ok)
            #expect(response.headers[.contentLength] == "\(text.utf8.count)")
            #expect(response.body.readableBytes == text.utf8.count)
            #expect(body(response) == text)
        }
    }

    @Test func propfindWithoutADepthIsRefused() async throws {
        let env = try await Env()
        try await env.run { client in
            let check8 = try await send(client, propfind, "/dav/", secret: readSecret)
            #expect(check8.status == .forbidden)
        }
    }

    @Test func temporaryFilesAreNotVisibleAndOrphansAreRemovedAtStart() async throws {
        let env = try await Env()
        try Env.write(env.root, DAVStore.temporaryPrefix + "left-over", "half")
        try Env.write(env.root, "Folder/" + DAVStore.temporaryPrefix + "left-over", "half")
        try await env.run { client in
            try await client.execute(uri: "/dav/", method: propfind, headers: headers(readSecret, [(.depth, "1")])) {
                #expect(!hrefs($0).contains { $0.contains(DAVStore.temporaryPrefix) })
            }
            let check9 = try await send(client, .get, "/dav/" + DAVStore.temporaryPrefix + "left-over")
            #expect(check9.status == .forbidden)
        }
        env.server.services[0].store.removeOrphanedTemporaryFiles(olderThan: 60, now: Date().addingTimeInterval(3600))
        #expect(!exists(env, DAVStore.temporaryPrefix + "left-over"))
        #expect(!exists(env, "Folder/" + DAVStore.temporaryPrefix + "left-over"))
        #expect(exists(env, "Plán.md"))
    }
}

struct DAVLimitTests {
    @Test func aBodyBiggerThanItsLengthSaysIsStillStoppedAtTheLimit() async throws {
        // As a body without a length (chunked) would be: the header does not give the size away.
        let env = try await Env { $0.maxRequestBytes = 2048 }
        try await env.run { client in
            let response = try await send(
                client, .put, "/dav/big.bin", [(.contentLength, "10")], body: String(repeating: "x", count: 5000))
            #expect(response.status == .contentTooLarge)
            #expect(!exists(env, "big.bin"))
            let names = try FileManager.default.contentsOfDirectory(atPath: env.root.path)
            #expect(!names.contains { $0.hasPrefix(DAVStore.temporaryPrefix) })
        }
    }
}

struct DAVScopeTests {
    @Test func aTokenWithoutTheDavScopeCannotUseWebDAV() async throws {
        let env = try await Env {
            $0.tokens.append(AccessToken(name: "agent", secret: "agent-secret-0123456789abcdefg", permission: .write))
            $0.tokens.append(
                AccessToken(name: "sync", secret: "sync-secret-0123456789abcdefgh", permission: .write, scopes: [.dav]))
        }
        try await env.run { client in
            let agent = "agent-secret-0123456789abcdefg"
            let sync = "sync-secret-0123456789abcdefgh"
            let check10 = try await send(client, propfind, "/dav/", secret: agent, [(.depth, "0")])
            #expect(check10.status == .unauthorized)
            let check11 = try await send(client, .put, "/dav/x.md", secret: agent, body: "x")
            #expect(check11.status == .unauthorized)
            #expect(!exists(env, "x.md"))
            let code12320 = try await send(client, propfind, "/dav/", secret: sync, [(.depth, "0")])
            #expect(code12320.status.code == 207)
            // The sync token is not an MCP token.
            var fields = bearer(sync)
            fields[.contentType] = "application/json"
            fields[.accept] = "application/json, text/event-stream"
            let call = rpc("tools/list")
            let status = try await client.execute(uri: "/mcp", method: .post, headers: fields, body: call) { $0.status }
            #expect(status == .unauthorized)
        }
    }
}

struct IndexIsolationTests {
    /// A copy of a vault has the same `vault.id`; the index folder must still be a different one.
    @Test func vaultsWithTheSameIdGetDifferentDefaultIndexFolders() throws {
        let id = UUID()
        let base = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("n62-\(UUID().uuidString)")
        let main = try NoteServer.defaultIndexDirectory(vaultID: id, name: "main", shared: true, base: base)
        let sandbox = try NoteServer.defaultIndexDirectory(vaultID: id, name: "sandbox", shared: true, base: base)
        #expect(main != sandbox)
        // One vault keeps the folder it always had (an existing index is not thrown away).
        let single = try NoteServer.defaultIndexDirectory(vaultID: id, name: "main", shared: false, base: base)
        #expect(single.lastPathComponent == "index")
        #expect(single.deletingLastPathComponent().lastPathComponent == id.uuidString)
    }

    struct Folders {
        var base: URL
        var main: URL
        var sandbox: URL
    }

    private func copiedVaults() throws -> Folders {
        let base = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath()
            .appendingPathComponent("note62d-\(UUID().uuidString)", isDirectory: true)
        let main = base.appendingPathComponent("main", isDirectory: true)
        try Env.write(main, "Hlavní.md", "# Hlavní\n")
        _ = try Vault.open(at: main)
        let sandbox = base.appendingPathComponent("sandbox", isDirectory: true)
        try FileManager.default.copyItem(at: main, to: sandbox)
        try FileManager.default.removeItem(at: sandbox.appendingPathComponent("Hlavní.md"))
        try Env.write(sandbox, "Pískoviště.md", "# Pískoviště\n")
        return Folders(base: base, main: main, sandbox: sandbox)
    }

    @Test func twoVaultsWithTheSameIdAndTheirOwnIndexFoldersDoNotSeeEachOther() async throws {
        let folders = try copiedVaults()
        defer { try? FileManager.default.removeItem(at: folders.base) }
        let mainID = try Vault.open(at: folders.main).id
        let sandboxID = try Vault.open(at: folders.sandbox).id
        #expect(mainID == sandboxID)
        var configuration = ServerConfiguration(
            vaults: [
                VaultConfiguration(
                    name: "main", path: folders.main.path,
                    indexDirectory: folders.base.appendingPathComponent("i1").path),
                VaultConfiguration(
                    name: "sandbox", path: folders.sandbox.path,
                    indexDirectory: folders.base.appendingPathComponent("i2").path),
            ])
        configuration.tokens = [
            AccessToken(name: "m", secret: readSecret, permission: .read, vaults: ["main"]),
            AccessToken(name: "s", secret: writeSecret, permission: .read, vaults: ["sandbox"]),
        ]
        let server = try NoteServer(configuration: configuration, log: { _ in })
        try await server.synchronize()
        try await server.makeApplication().test(.router) { client in
            func listing(_ uri: String, _ secret: String) async throws -> String {
                var fields = bearer(secret)
                fields[.contentType] = "application/json"
                fields[.accept] = "application/json, text/event-stream"
                let call = rpc("tools/call", ["name": "list_notes", "arguments": [:]])
                return try await client.execute(uri: uri, method: .post, headers: fields, body: call) { body($0) }
            }
            let sandbox = try await listing("/v/sandbox/mcp", writeSecret)
            #expect(sandbox.contains("Pískoviště") && !sandbox.contains("Hlavní"))
            let main = try await listing("/v/main/mcp", readSecret)
            #expect(main.contains("Hlavní") && !main.contains("Pískoviště"))
        }
    }

    @Test func twoVaultsThatWouldShareAnIndexFolderDoNotStart() throws {
        let folders = try copiedVaults()
        defer { try? FileManager.default.removeItem(at: folders.base) }
        let shared = folders.base.appendingPathComponent("shared").path
        let configuration = ServerConfiguration(
            vaults: [
                VaultConfiguration(name: "main", path: folders.main.path, indexDirectory: shared),
                VaultConfiguration(name: "sandbox", path: folders.sandbox.path, indexDirectory: shared),
            ])
        #expect(throws: ConfigurationError.self) { try NoteServer(configuration: configuration, log: { _ in }) }
    }

    @Test func aRefusedStartLeavesNothingOnTheDisk() throws {
        let base = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath()
            .appendingPathComponent("note62d-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }
        var configuration = ServerConfiguration(
            vaults: [
                VaultConfiguration(name: "one", path: base.appendingPathComponent("a").path),
                VaultConfiguration(name: "two", path: base.appendingPathComponent("a/b").path),
            ])
        configuration.allowInit = true
        #expect(throws: ConfigurationError.self) { try NoteServer(configuration: configuration, log: { _ in }) }
        #expect(!FileManager.default.fileExists(atPath: base.appendingPathComponent("a").path))
    }

    @Test func anIndexInsideAnotherVaultIsRefused() throws {
        let folders = try copiedVaults()
        defer { try? FileManager.default.removeItem(at: folders.base) }
        let configuration = ServerConfiguration(
            vaults: [
                VaultConfiguration(
                    name: "main", path: folders.main.path,
                    indexDirectory: folders.base.appendingPathComponent("i1").path),
                VaultConfiguration(
                    name: "sandbox", path: folders.sandbox.path,
                    indexDirectory: folders.main.appendingPathComponent("index-of-sandbox").path),
            ])
        #expect(throws: ConfigurationError.self) { try NoteServer(configuration: configuration, log: { _ in }) }
    }

    @Test func foldersAreComparedByTheirRealPlace() throws {
        let base = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath()
            .appendingPathComponent("note62d-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let real = base.appendingPathComponent("real", isDirectory: true)
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: base.appendingPathComponent("link"), withDestinationURL: real)
        // A link to a folder is that folder; one that does not exist yet is judged by the folder it will be in.
        #expect(throws: ConfigurationError.self) {
            try NoteServer.checkIsolation([
                NoteServer.VaultPlace(name: "a", root: real, index: nil),
                NoteServer.VaultPlace(name: "b", root: base.appendingPathComponent("link/inner"), index: nil),
            ])
        }
        #if canImport(Darwin)
        // The file systems of a Mac ignore case: `Real` is `real`.
        #expect(throws: ConfigurationError.self) {
            try NoteServer.checkIsolation([
                NoteServer.VaultPlace(name: "a", root: real, index: nil),
                NoteServer.VaultPlace(name: "b", root: base.appendingPathComponent("REAL/inner"), index: nil),
            ])
        }
        #endif
        try NoteServer.checkIsolation([
            NoteServer.VaultPlace(name: "a", root: real, index: nil),
            NoteServer.VaultPlace(name: "b", root: base.appendingPathComponent("other"), index: nil),
        ])
    }

    @Test func aVaultInsideAnotherDoesNotStart() throws {
        let folders = try copiedVaults()
        defer { try? FileManager.default.removeItem(at: folders.base) }
        let inner = folders.main.appendingPathComponent("inner", isDirectory: true)
        try Env.write(inner, "x.md", "# x\n")
        _ = try Vault.open(at: inner)
        let configuration = ServerConfiguration(
            vaults: [
                VaultConfiguration(
                    name: "main", path: folders.main.path,
                    indexDirectory: folders.base.appendingPathComponent("i1").path),
                VaultConfiguration(
                    name: "inner", path: inner.path, indexDirectory: folders.base.appendingPathComponent("i2").path),
            ])
        #expect(throws: ConfigurationError.self) { try NoteServer(configuration: configuration, log: { _ in }) }
    }
}

struct ChangeFeedTests {
    @Test func theEchoOfOurOwnWriteIsUsedUpByTheFirstReport() async throws {
        let log = ChangeLog()
        await log.recordOwn([(path: "a.md", etag: "\"1\"")])
        #expect(await log.isEcho(path: "a.md", etag: "\"1\""))
        // The mark is gone: the same report again, or a later write by someone else, is a change.
        #expect(!(await log.isEcho(path: "a.md", etag: "\"1\"")))
        await log.recordOwn([(path: "a.md", etag: "\"1\"")])
        #expect(!(await log.isEcho(path: "a.md", etag: "\"2\"")))  // changed again by someone else
        #expect(!(await log.isEcho(path: "a.md", etag: "\"1\"")))  // and the mark did not survive that
        #expect(!(await log.isEcho(path: "b.md", etag: "\"1\"")))
    }

    @Test func aMarkExpires() async throws {
        let log = ChangeLog()
        let start = Date()
        await log.recordOwn([(path: "a.md", etag: "\"1\"")], now: start)
        #expect(
            !(await log.isEcho(path: "a.md", etag: "\"1\"", now: start.addingTimeInterval(ChangeLog.echoWindow + 1))))
    }

    @Test func aDeletionIsNeverAnEcho() async throws {
        // A: WebDAV deletes a.md, another program creates it and deletes it again: both deletions are reported.
        let log = ChangeLog()
        await log.recordOwn([(path: "a.md", etag: nil)])
        #expect(!(await log.isEcho(path: "a.md", etag: nil)))
        #expect(!(await log.isEcho(path: "a.md", etag: nil)))
    }

    @Test func aMoveThatIsUndoneByAnotherProgramIsNotLost() async throws {
        // B: WebDAV moves x to y; another program moves y to x and back. A rename changes neither size, time nor
        // inode, so the version of y is the same as after our move: only the first report is the echo.
        let log = ChangeLog()
        await log.recordOwn([(path: "x.md", etag: nil), (path: "y.md", etag: "\"same\"")])
        #expect(await log.isEcho(path: "y.md", etag: "\"same\""))
        #expect(!(await log.isEcho(path: "y.md", etag: "\"same\"")))
        #expect(!(await log.isEcho(path: "x.md", etag: "\"same\"")))
    }

    @Test func aRescanMakesEveryCursorAReset() async throws {
        let log = ChangeLog()
        await log.record(["a.md"])
        let before = await log.cursor
        await log.invalidate()
        #expect(await log.changes(since: before).reset)
        let after = await log.cursor
        await log.record(["b.md"])
        let answer = await log.changes(since: after)
        #expect(!answer.reset && answer.paths == ["b.md"])
    }

    @Test func aChangeMadeOutsideWebDAVReachesTheLog() async throws {
        // Not ready yet: the state turns ready only once the watcher is armed and the first scan is done.
        let env = try await Env(ready: false)
        let watching = Task { await env.server.indexAndWatch() }
        defer { watching.cancel() }
        try await env.run { client in
            func changes(since: String?) async throws -> ChangesAnswer {
                let query =
                    since.map { "?since=" + $0.addingPercentEncoding(withAllowedCharacters: .alphanumerics)! } ?? ""
                return try await client.execute(
                    uri: "/dav/.note62d/changes" + query, method: .get, headers: basic(readSecret)
                ) {
                    let value = json($0)
                    return ChangesAnswer(
                        cursor: value?["cursor"]?.stringValue ?? "",
                        paths: value?["paths"]?.arrayValue?.compactMap(\.stringValue) ?? [],
                        reset: value?["reset"] == true)
                }
            }
            let start = try await changes(since: nil).cursor
            var ready = false
            for _ in 0..<100 where !ready {
                ready = await env.server.state.phase == .ready
                if !ready { try await Task.sleep(for: .milliseconds(100)) }
            }
            try Env.write(env.root, "Přidaná.md", "# Přidaná\n")
            try Env.write(env.root, "Private/Skryté.md", "# hidden\n")
            var seen: [String] = []
            for _ in 0..<100 where !seen.contains("Přidaná.md") {
                try await Task.sleep(for: .milliseconds(100))
                let answer = try await changes(since: start)
                seen = answer.paths.map { $0.precomposedStringWithCanonicalMapping }
                if answer.reset { break }
            }
            #expect(seen.contains("Přidaná.md"))
            #expect(!seen.contains { $0.contains("Private") || $0.contains(DAVStore.temporaryPrefix) })
        }
    }
}

private struct ChangesAnswer {
    var cursor: String
    var paths: [String]
    var reset: Bool
}

struct IgnoredPathsTests {
    private func monitor(_ env: Env, interval: TimeInterval = 0) -> IgnoredPathsMonitor {
        let service = env.server.services[0]
        return IgnoredPathsMonitor(
            vault: service.vault, store: service.store, changes: service.changes, interval: interval)
    }

    @Test func aChangeInAnIgnoredPathReachesTheLog() async throws {
        // `.git` is ignored by the built-in rules, the watcher never reports it, yet WebDAV serves it.
        let env = try await Env()
        let log = env.server.services[0].changes
        let monitor = monitor(env)
        try Env.write(env.root, ".git/config", "one")
        await monitor.refresh()  // the first look takes the picture
        let cursor = await log.cursor
        try Env.write(env.root, ".git/config", "two, longer")
        try Env.write(env.root, ".git/new/file", "x")
        await monitor.refresh()
        let answer = await log.changes(since: cursor)
        #expect(!answer.reset)
        #expect(Set(answer.paths).isSuperset(of: [".git/config", ".git/new", ".git/new/file"]))
        // Nothing changed: nothing new.
        let again = await log.changes(since: answer.cursor)
        await monitor.refresh()
        let quiet = await log.changes(since: again.cursor)
        #expect(quiet.paths.isEmpty && !quiet.reset)
        // A deletion too.
        try FileManager.default.removeItem(at: env.root.appendingPathComponent(".git/config"))
        await monitor.refresh()
        let gone = await log.changes(since: quiet.cursor)
        #expect(gone.paths.contains(".git/config"))
    }

    @Test func theAnswerOfTheChangesRequestIsUpToDate() async throws {
        let env = try await Env()
        try Env.write(env.root, ".git/HEAD", "a")
        try await env.run { client in
            func ask(_ since: String?) async throws -> (String, [String]) {
                let query =
                    since.map { "?since=" + $0.addingPercentEncoding(withAllowedCharacters: .alphanumerics)! } ?? ""
                let response = try await send(client, .get, "/dav/.note62d/changes" + query)
                let value = try #require(json(response))
                let paths = (value["paths"]?.arrayValue ?? []).compactMap(\.stringValue)
                return (value["cursor"]?.stringValue ?? "", paths)
            }
            let first = try await ask(nil)
            try Env.write(env.root, ".git/HEAD", "changed for good")
            try await Task.sleep(for: .seconds(1.2))
            let second = try await ask(first.0)
            #expect(second.1.contains(".git/HEAD"))
        }
    }
}

struct LinkedVaultTests {
    @Test func aVaultGivenAsALinkIsServedAndItsRootIsChecked() async throws {
        let env = try await Env {
            let real = URL(fileURLWithPath: $0.vaults[0].path)
            let link = real.deletingLastPathComponent().appendingPathComponent("link")
            try? FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
            $0.vaults[0].path = link.path
        }
        try await env.run { client in
            let listing = try await client.execute(
                uri: "/dav/", method: propfind, headers: headers(readSecret, [(.depth, "1")])
            ) { $0 }
            #expect(listing.status.code == 207)
            #expect(hrefs(listing).contains { $0.hasSuffix("/Ostatní.md") })
            let written = try await send(client, .put, "/dav/new.md", body: "# New\n")
            #expect(written.status == .created)
            let again = try await send(client, .get, "/dav/new.md", secret: readSecret)
            #expect(again.status == .ok)
        }
        #expect(exists(env, "new.md"))
    }
}
