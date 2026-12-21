import Foundation
import HTTPTypes
import Hummingbird
import HummingbirdTesting
import MCPKit
import Testing

@testable import Note62dKit

let propfind = HTTPRequest.Method("PROPFIND")!
let mkcol = HTTPRequest.Method("MKCOL")!
let move = HTTPRequest.Method("MOVE")!

func basic(_ secret: String, user: String = "anyone") -> HTTPFields {
    [.authorization: "Basic " + Data("\(user):\(secret)".utf8).base64EncodedString()]
}

func headers(_ secret: String, _ more: [(HTTPField.Name, String)] = []) -> HTTPFields {
    var result = basic(secret)
    for (name, value) in more { result[name] = value }
    return result
}

private func put(
    _ client: any TestClientProtocol, _ path: String, _ text: String, _ extra: [(HTTPField.Name, String)] = [],
    secret: String = writeSecret
) async throws -> TestResponse {
    try await client.execute(
        uri: "/dav/" + path, method: .put, headers: headers(secret, extra), body: ByteBuffer(string: text)
    ) { $0 }
}

func hrefs(_ response: TestResponse) -> [String] {
    let text = body(response)
    return text.components(separatedBy: "<d:href>").dropFirst().compactMap {
        $0.components(separatedBy: "</d:href>").first
    }
    .map { ($0.removingPercentEncoding ?? $0).precomposedStringWithCanonicalMapping }
}

struct DAVAuthenticationTests {
    @Test func everythingNeedsALogin() async throws {
        let env = try await Env()
        try await env.run { client in
            for method in [HTTPRequest.Method.get, propfind, .put, .delete, .options] {
                try await client.execute(uri: "/dav/", method: method) { response in
                    #expect(response.status == .unauthorized)
                    #expect(response.headers[.wwwAuthenticate]?.hasPrefix("Basic ") == true)
                }
            }
            try await client.execute(uri: "/dav/", method: propfind, headers: basic("wrong-secret-0123456789abcdef")) {
                #expect($0.status == .unauthorized)
            }
        }
    }

    @Test func basicWithAnyUserNameAndBearerBothWork() async throws {
        let env = try await Env()
        try await env.run { client in
            try await client.execute(
                uri: "/dav/", method: propfind, headers: basic(readSecret, user: "someone").merging([.depth: "0"])
            ) { #expect($0.status.code == 207) }
            try await client.execute(
                uri: "/dav/", method: propfind, headers: bearer(readSecret).merging([.depth: "0"])
            ) { #expect($0.status.code == 207) }
            // The secret as the user name does not count.
            try await client.execute(
                uri: "/dav/", method: propfind, headers: basic("x", user: readSecret).merging([.depth: "0"])
            ) { #expect($0.status == .unauthorized) }
        }
    }

    @Test func aReadTokenCannotWrite() async throws {
        let env = try await Env()
        try await env.run { client in
            let response = try await put(client, "x.md", "text", secret: readSecret)
            #expect(response.status == .forbidden)
            try await client.execute(uri: "/dav/Ostatn%C3%AD.md", method: .get, headers: basic(readSecret)) {
                #expect($0.status == .ok)
            }
        }
    }

    @Test func optionsAnnouncesNote62d() async throws {
        let env = try await Env()
        try await env.run { client in
            try await client.execute(uri: "/dav/", method: .options, headers: basic(readSecret)) { response in
                #expect(response.status == .ok)
                #expect(response.headers[.dav] == "1")
                #expect(response.headers[.xNote62Server]?.hasPrefix("note62d/") == true)
                #expect(response.headers[.xNote62Features] == "changes, notify, delete-if-empty")
                #expect(response.headers[.allow]?.contains("MOVE") == true)
            }
        }
    }

    @Test func theTokenIsNeverInTheLog() async throws {
        let box = LogBox()
        let env = try await Env(log: { box.add($0) })
        try await env.run { client in
            _ = try await client.execute(uri: "/dav/", method: propfind, headers: basic(writeSecret)) { $0 }
            let bad = basic("bad-secret-0123456789abcdef")
            _ = try await client.execute(uri: "/dav/", method: propfind, headers: bad) { $0 }
        }
        #expect(!box.text.contains(writeSecret))
        #expect(!box.text.contains("bad-secret"))
    }
}

extension HTTPFields {
    func merging(_ more: [HTTPField.Name: String]) -> HTTPFields {
        var result = self
        for (name, value) in more { result[name] = value }
        return result
    }
}

final class LogBox: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    func add(_ line: String) {
        lock.lock()
        lines.append(line)
        lock.unlock()
    }
    var text: String {
        lock.lock()
        defer { lock.unlock() }
        return lines.joined(separator: "\n")
    }
}

struct DAVMethodTests {
    @Test func putGetHeadAndConditions() async throws {
        let env = try await Env()
        try await env.run { client in
            let created = try await put(client, "Nová.md", "# Nová\n", [(.ifNoneMatch, "*")])
            #expect(created.status == .created)
            let etag = try #require(created.headers[.eTag])
            #expect(!etag.hasPrefix("W/"))

            try await client.execute(uri: "/dav/Nov%C3%A1.md", method: .get, headers: basic(readSecret)) { response in
                #expect(response.status == .ok)
                #expect(body(response) == "# Nová\n")
                #expect(response.headers[.eTag] == etag)
            }
            try await client.execute(uri: "/dav/Nov%C3%A1.md", method: .head, headers: basic(readSecret)) { response in
                #expect(response.status == .ok)
                #expect(response.headers[.contentLength] == "\("# Nová\n".utf8.count)")
                #expect(response.body.readableBytes == 0)
            }
            try await client.execute(
                uri: "/dav/Nov%C3%A1.md", method: .get, headers: headers(readSecret, [(.ifNoneMatch, etag)])
            ) { #expect($0.status == .notModified) }

            // A second create-only write and a write over a changed file are refused and change nothing.
            #expect(try await put(client, "Nová.md", "x", [(.ifNoneMatch, "*")]).status == .preconditionFailed)
            #expect(
                try await put(client, "Nová.md", "x", [(.ifMatch, "\"note62-probe-no-such-version\"")]).status
                    == .preconditionFailed)
            let updated = try await put(client, "Nová.md", "# Nová 2\n", [(.ifMatch, etag)])
            #expect(updated.status == .noContent)
            #expect(updated.headers[.eTag] != etag)
            // The old version no longer matches.
            #expect(try await put(client, "Nová.md", "late", [(.ifMatch, etag)]).status == .preconditionFailed)
            #expect(try String(contentsOf: env.root.appendingPathComponent("Nová.md"), encoding: .utf8) == "# Nová 2\n")
        }
    }

    @Test func aWriteLeavesNoTemporaryFileAndTheSameSizeGetsAnotherVersion() async throws {
        let env = try await Env()
        try await env.run { client in
            let first = try await put(client, "a.md", "1111")
            let second = try await put(client, "a.md", "2222")
            #expect(first.headers[.eTag] != second.headers[.eTag])
        }
        let names = try FileManager.default.contentsOfDirectory(atPath: env.root.path)
        #expect(!names.contains { $0.hasPrefix(DAVStore.temporaryPrefix) })
    }

    @Test func propfindListsOneLevelWithoutHiddenThings() async throws {
        let env = try await Env()
        try await env.run { client in
            _ = try await put(client, "Složka.md", "x")
            let depth1 = headers(readSecret, [(.depth, "1")])
            try await client.execute(uri: "/dav/", method: propfind, headers: depth1) { response in
                #expect(response.status.code == 207)
                let list = hrefs(response)
                #expect(list.first == "/dav/")
                #expect(list.contains("/dav/Plán.md"), "\(list)")
                #expect(list.contains("/dav/Složka.md"))
                // `.note62/` is there for the files of the lock state only (LockMetadataTests).
                #expect(!list.contains { $0.contains("Private") || $0.contains(".note62/") && $0 != "/dav/.note62/" })
                #expect(body(response).contains("<d:getetag>"))
                #expect(body(response).contains("<d:collection/>"))
            }
            try await client.execute(uri: "/dav/", method: propfind, headers: headers(readSecret, [(.depth, "0")])) {
                #expect(hrefs($0) == ["/dav/"])
            }
            try await client.execute(uri: "/dav/", method: propfind, headers: headers(readSecret)) {
                #expect($0.status == .forbidden)  // Depth: infinity is refused
            }
            try await client.execute(
                uri: "/dav/nic.md", method: propfind, headers: headers(readSecret, [(.depth, "0")])
            ) {
                #expect($0.status == .notFound)
            }
        }
    }

    @Test func moveHonoursIfMatchOnTheSource() async throws {
        let env = try await Env()
        try await env.run { client in
            let auth = { (more: [(HTTPField.Name, String)]) in headers(writeSecret, more) }
            let created = try await put(client, "src.md", "one")
            let stale = try #require(created.headers[.eTag])
            let replaced = try await put(client, "src.md", "two", [(.ifMatch, stale)])
            let current = try #require(replaced.headers[.eTag])
            let destination = "http://public.example/dav/moved.md"
            // The version the client saw has been replaced: refused, nothing moves.
            try await client.execute(
                uri: "/dav/src.md", method: move, headers: auth([(.destination, destination), (.ifMatch, stale)])
            ) { #expect($0.status == .preconditionFailed) }
            #expect(FileManager.default.fileExists(atPath: env.root.appendingPathComponent("src.md").path))
            #expect(!FileManager.default.fileExists(atPath: env.root.appendingPathComponent("moved.md").path))
            // A weak tag never matches, the current one does.
            try await client.execute(
                uri: "/dav/src.md", method: move,
                headers: auth([(.destination, destination), (.ifMatch, "W/" + current)])
            ) { #expect($0.status == .preconditionFailed) }
            try await client.execute(
                uri: "/dav/src.md", method: move, headers: auth([(.destination, destination), (.ifMatch, current)])
            ) { #expect($0.status == .created) }
            #expect(!FileManager.default.fileExists(atPath: env.root.appendingPathComponent("src.md").path))
        }
    }

    @Test func foldersMkcolMoveAndDelete() async throws {
        let env = try await Env()
        try await env.run { client in
            let auth = { (more: [(HTTPField.Name, String)]) in headers(writeSecret, more) }
            try await client.execute(uri: "/dav/a/b/", method: mkcol, headers: auth([])) {
                #expect($0.status == .conflict)
            }
            try await client.execute(uri: "/dav/a/", method: mkcol, headers: auth([])) {
                #expect($0.status == .created)
            }
            try await client.execute(uri: "/dav/a/", method: mkcol, headers: auth([])) {
                #expect($0.status == .methodNotAllowed)
            }
            #expect(try await put(client, "a/one.md", "1").status == .created)
            // A write into a folder that is not there needs the folder first.
            #expect(try await put(client, "zzz/one.md", "1").status == .conflict)

            let destination = "http://public.example/dav/a/two.md"
            try await client.execute(
                uri: "/dav/a/one.md", method: move, headers: auth([(.destination, destination), (.overwrite, "F")])
            ) { #expect($0.status == .created) }
            #expect(try await put(client, "a/three.md", "3").status == .created)
            try await client.execute(
                uri: "/dav/a/three.md", method: move, headers: auth([(.destination, destination), (.overwrite, "F")])
            ) { #expect($0.status == .preconditionFailed) }
            try await client.execute(
                uri: "/dav/a/three.md", method: move, headers: auth([(.destination, destination)])
            ) { #expect($0.status == .noContent) }
            try await client.execute(
                uri: "/dav/a/missing.md", method: move, headers: auth([(.destination, "/dav/a/x.md")])
            ) { #expect($0.status == .notFound) }
            try await client.execute(
                uri: "/dav/a/two.md", method: move, headers: auth([(.destination, "/elsewhere/x.md")])
            ) { #expect($0.status == .badGateway) }

            try await client.execute(uri: "/dav/a/two.md", method: .delete, headers: auth([(.ifMatch, "\"nope\"")])) {
                #expect($0.status == .preconditionFailed)
            }
            try await client.execute(uri: "/dav/a/", method: .delete, headers: auth([])) {
                #expect($0.status == .noContent)
            }
            try await client.execute(uri: "/dav/a/", method: .delete, headers: auth([])) {
                #expect($0.status == .notFound)
            }
        }
    }

    @Test func excludedAndInternalPathsDoNotExist() async throws {
        let env = try await Env()
        try await env.run { client in
            try await client.execute(uri: "/dav/Private/Tajn%C3%A9.md", method: .get, headers: basic(writeSecret)) {
                #expect($0.status == .notFound)
            }
            try await client.execute(uri: "/dav/private/Tajn%C3%A9.md", method: .get, headers: basic(writeSecret)) {
                #expect($0.status == .notFound)  // another spelling of the same folder
            }
            #expect(try await put(client, "Private/x.md", "x").status == .forbidden)
            #expect(try await put(client, ".note62/x.json", "x").status == .forbidden)
            try await client.execute(uri: "/dav/.note62/vault.json", method: .get, headers: basic(writeSecret)) {
                #expect($0.status == .notFound)
            }
            try await client.execute(
                uri: "/dav/Ostatn%C3%AD.md", method: move,
                headers: headers(writeSecret, [(.destination, "/dav/Private/x.md")])
            ) { #expect($0.status == .forbidden) }
            #expect(!FileManager.default.fileExists(atPath: env.root.appendingPathComponent("Private/x.md").path))
        }
    }

    @Test func pathsCannotLeaveTheVault() async throws {
        let env = try await Env()
        let outside = env.base.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try Data("secret".utf8).write(to: outside.appendingPathComponent("s.txt"))
        try FileManager.default.createSymbolicLink(
            at: env.root.appendingPathComponent("link"), withDestinationURL: outside)
        try FileManager.default.createSymbolicLink(
            at: env.root.appendingPathComponent("file-link.md"),
            withDestinationURL: outside.appendingPathComponent("s.txt"))
        try await env.run { client in
            for path in ["../outside/s.txt", "%2e%2e/outside/s.txt", "a/../../outside/s.txt", "..%2foutside%2fs.txt"] {
                try await client.execute(uri: "/dav/" + path, method: .get, headers: basic(writeSecret)) {
                    #expect($0.status != .ok, "\(path)")
                    #expect(!body($0).contains("secret"))
                }
                #expect(try await put(client, path + ".new", "x").status != .created, "\(path)")
            }
            try await client.execute(uri: "/dav/link/s.txt", method: .get, headers: basic(writeSecret)) {
                #expect($0.status == .forbidden)
            }
            try await client.execute(uri: "/dav/file-link.md", method: .get, headers: basic(writeSecret)) {
                #expect($0.status == .forbidden)
            }
            #expect(try await put(client, "link/new.txt", "x").status == .forbidden)
            #expect(try await put(client, "file-link.md", "overwritten").status == .forbidden)
            try await client.execute(uri: "/dav/", method: propfind, headers: headers(readSecret, [(.depth, "1")])) {
                #expect(!hrefs($0).contains { $0.contains("link") })
            }
        }
        #expect(!FileManager.default.fileExists(atPath: outside.appendingPathComponent("new.txt").path))
        #expect(try String(contentsOf: outside.appendingPathComponent("s.txt"), encoding: .utf8) == "secret")
    }

    @Test func aFileOverTheLimitIsRefusedClearly() async throws {
        let env = try await Env { $0.maxRequestBytes = 2048 }
        try await env.run { client in
            let response = try await put(client, "big.bin", String(repeating: "x", count: 5000))
            #expect(response.status == .contentTooLarge)
            #expect(body(response).contains("2048"))
            #expect(!FileManager.default.fileExists(atPath: env.root.appendingPathComponent("big.bin").path))
            #expect(try await put(client, "small.bin", String(repeating: "x", count: 2000)).status == .created)
        }
    }

    @Test func davCanBeSwitchedOff() async throws {
        let env = try await Env { $0.davEnabled = false }
        try await env.run { client in
            try await client.execute(uri: "/dav/", method: propfind, headers: basic(readSecret)) {
                #expect($0.status == .notFound)
            }
        }
    }
}

struct DAVProxyTests {
    @Test func theHrefsCarryTheForwardedPrefixOnlyWhenItIsTrusted() async throws {
        let trusted = try await Env { $0.trustForwardedHeaders = true }
        try await trusted.run { client in
            let forwarded = headers(readSecret, [(.depth, "1"), (.xForwardedPrefix, "/notes")])
            try await client.execute(uri: "/dav/", method: propfind, headers: forwarded) {
                #expect(hrefs($0).first == "/notes/dav/")
                #expect(hrefs($0).contains("/notes/dav/Plán.md"))
            }
            // The proxy that leaves its prefix in the path works too.
            try await client.execute(uri: "/notes/dav/", method: propfind, headers: forwarded) {
                #expect(hrefs($0).first == "/notes/dav/")
            }
            // A prefix that is not a plain path is ignored.
            try await client.execute(
                uri: "/dav/", method: propfind,
                headers: headers(readSecret, [(.depth, "0"), (.xForwardedPrefix, "/a/../b")])
            ) { #expect(hrefs($0) == ["/dav/"]) }
        }
        let plain = try await Env()
        try await plain.run { client in
            try await client.execute(
                uri: "/dav/", method: propfind,
                headers: headers(readSecret, [(.depth, "0"), (.xForwardedPrefix, "/notes")])
            ) { #expect(hrefs($0) == ["/dav/"]) }
        }
    }

    @Test func aConfiguredPublicPathIsUsedOnlyWhenTheClientUsedIt() async throws {
        let env = try await Env { $0.publicPath = "/sync" }
        try await env.run { client in
            let depth0 = headers(readSecret, [(.depth, "0")])
            try await client.execute(uri: "/sync/dav/", method: propfind, headers: depth0) {
                #expect(hrefs($0) == ["/sync/dav/"])
            }
            // A client that did not go through the prefix is not given addresses with it.
            try await client.execute(uri: "/dav/", method: propfind, headers: headers(readSecret, [(.depth, "0")])) {
                #expect(hrefs($0) == ["/dav/"])
            }
            try await client.execute(
                uri: "/sync/dav/Ostatn%C3%AD.md", method: move,
                headers: headers(writeSecret, [(.destination, "https://x.example/sync/dav/B.md")])
            ) { #expect($0.status == .created) }
            // The health check answers with and without the prefix.
            for uri in ["/healthz", "/sync/healthz"] {
                try await client.execute(uri: uri, method: .get) { #expect($0.status == .ok, "\(uri)") }
            }
        }
    }

    @Test func healthzAnswersBehindATrustedPrefixToo() async throws {
        let env = try await Env { $0.trustForwardedHeaders = true }
        try await env.run { client in
            try await client.execute(uri: "/healthz", method: .get, headers: [.xForwardedPrefix: "/notes"]) {
                #expect($0.status == .ok)
            }
        }
    }

    @Test func aForwardedPrefixWithAnythingButPlainSegmentsIsIgnored() async throws {
        let env = try await Env { $0.trustForwardedHeaders = true }
        try await env.run { client in
            for bad in ["/a?b", "/a#b", "/a%2Fb", "/%2e%2e", "/a b", "/a:b"] {
                try await client.execute(
                    uri: "/dav/", method: propfind,
                    headers: headers(readSecret, [(.depth, "0"), (.xForwardedPrefix, bad)])
                ) { #expect(hrefs($0) == ["/dav/"], "\(bad)") }
            }
        }
    }
}

struct ChangeLogTests {
    @Test func reportsPathsSinceACursorAndResetsOnAnUnknownOne() async throws {
        let log = ChangeLog(limit: 3)
        let start = await log.cursor
        await log.record(["a.md"])
        let afterA = await log.cursor
        await log.record(["b.md", "a.md"])
        let answer = await log.changes(since: start)
        #expect(!answer.reset)
        #expect(answer.paths == ["a.md", "b.md"])
        #expect(await log.changes(since: afterA).paths == ["b.md", "a.md"])
        #expect(await log.changes(since: answer.cursor).paths.isEmpty)
        #expect(await log.changes(since: nil).reset)
        #expect(await log.changes(since: "other:1").reset)
        #expect(await log.changes(since: "garbage").reset)
        // The log is bounded: a cursor from before its start cannot be answered.
        await log.record(["c.md", "d.md", "e.md"])
        #expect(await log.changes(since: start).reset)
        #expect(await log.changes(since: afterA).reset)
    }

    @Test func aRestartIsSeenAsAnotherEpoch() async {
        let first = ChangeLog()
        let second = ChangeLog()
        await first.record(["a.md"])
        #expect(await second.changes(since: await first.cursor).reset)
    }

    @Test func theEndpointReportsWritesOfTheClients() async throws {
        let env = try await Env()
        try await env.run { client in
            func changes(since: String?) async throws -> JSONValue? {
                let query =
                    since.map { "?since=" + $0.addingPercentEncoding(withAllowedCharacters: .alphanumerics)! } ?? ""
                return try await client.execute(
                    uri: "/dav/.note62d/changes" + query, method: .get, headers: basic(readSecret)
                ) { json($0) }
            }
            let initial = try #require(try await changes(since: nil))
            #expect(initial["reset"] == true)
            let cursor = try #require(initial["cursor"]?.stringValue)
            #expect(try await put(client, "new.md", "x").status == .created)
            try await client.execute(uri: "/dav/new.md", method: .delete, headers: basic(writeSecret)) { _ in }
            let answer = try #require(try await changes(since: cursor))
            #expect(answer["reset"] == false)
            #expect(answer["paths"]?.arrayValue?.compactMap(\.stringValue) == ["new.md"])
            // The log needs a login too.
            try await client.execute(uri: "/dav/.note62d/changes", method: .get) { #expect($0.status == .unauthorized) }
        }
    }
}
