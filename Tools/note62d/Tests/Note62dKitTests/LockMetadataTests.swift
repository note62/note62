import Foundation
import HTTPTypes
import Hummingbird
import HummingbirdTesting
import Testing
import VaultKit

@testable import Note62dKit

/// The lock state below `.note62/` (docs/13, docs/16): the journal, the key files, `locked.json` and the markers of
/// the locked folders are served to the clients, everything else below `.note62/` stays hidden.
struct LockMetadataTests {
    private func put(
        _ client: any TestClientProtocol, _ path: String, _ text: String = "{}"
    ) async throws -> HTTPResponse.Status {
        try await client.execute(
            uri: "/dav/" + path, method: .put, headers: headers(writeSecret), body: ByteBuffer(string: text)
        ) { $0.status }
    }

    private func status(
        _ client: any TestClientProtocol, _ method: HTTPRequest.Method, _ path: String,
        extra: [(HTTPField.Name, String)] = []
    ) async throws -> HTTPResponse.Status {
        try await client.execute(uri: "/dav/" + path, method: method, headers: headers(writeSecret, extra)) {
            $0.status
        }
    }

    private func listing(_ client: any TestClientProtocol, _ path: String) async throws -> [String] {
        try await client.execute(
            uri: "/dav/" + path, method: propfind, headers: headers(readSecret, [(.depth, "1")])
        ) { hrefs($0) }
    }

    private func prepareFolders(_ client: any TestClientProtocol) async throws {
        for folder in [
            ".note62/lock-journal", ".note62/lock-journal/acks", ".note62/lock-keys", ".note62/locked-folders",
        ] {
            #expect(try await status(client, mkcol, folder).code < 300, "\(folder)")
        }
    }

    @Test func theFilesOfTheLockStateAreWrittenReadAndDeleted() async throws {
        let env = try await Env()
        try await env.run { client in
            try await prepareFolders(client)
            let files = [
                ".note62/locked.json", ".note62/lock-journal/2026-1-dev-uuid.json",
                ".note62/lock-journal/acks/dev.json", ".note62/lock-keys/abc123.json",
                ".note62/locked-folders/0123456789abcdef.json",
            ]
            for file in files {
                #expect(try await put(client, file, "{\"a\":1}") == .created, "\(file)")
                try await client.execute(uri: "/dav/" + file, method: .get, headers: basic(readSecret)) {
                    #expect($0.status == .ok && body($0) == "{\"a\":1}", "\(file)")
                }
            }
            #expect(try await put(client, ".note62/locked.json", "{\"a\":2}") == .noContent)
            #expect(try await status(client, .delete, ".note62/lock-keys/abc123.json").code < 300)
            #expect(try await status(client, .get, ".note62/lock-keys/abc123.json") == .notFound)
        }
    }

    @Test func theMarksOfTheJournalsAreWrittenReadListedAndDeleted() async throws {
        let env = try await Env()
        try await env.run { client in
            try await prepareFolders(client)
            #expect(try await status(client, mkcol, ".note62/journals").code < 300)
            let file = ".note62/journals/0123456789abcdef.json"
            #expect(try await put(client, file, "{}") == .created)
            let names = try await listing(client, ".note62/journals/")
            #expect(names.contains("/dav/" + file), "\\(names)")
            #expect(try await status(client, .delete, file).code < 300)
            #expect(try await status(client, .get, file) == .notFound)
            for path in [".note62/journals/a.txt", ".note62/journals/.hidden.json", ".note62/journals/sub/a.json"] {
                #expect(try await put(client, path) == .forbidden, "\\(path)")
            }
            #expect(try await status(client, .delete, ".note62/journals") == .forbidden)
        }
    }

    /// A client deletes the files of a journal and then its mark; what an agent put into the trash of the server stays
    /// closed as it was (ADR 0015).
    @Test func theMarkOfADeletedJournalStaysWithItsEntriesInTheTrash() async throws {
        let env = try await Env()
        try await env.run { client in
            try await prepareFolders(client)
            let vault = try Vault.open(at: env.root)
            try Env.write(env.root, "Trip/a.md", "a")
            let journals = JournalStore(vault: vault)
            try journals.save(JournalSettings(path: "Trip"))
            try vault.moveToTrash("Trip/a.md")
            let file = ".note62/journals/\(JournalStore.identifier(for: "Trip")).json"
            #expect(try await status(client, .delete, file).code < 300)
            #expect(journals.marks().journals.isEmpty)
            #expect(JournalAgentAccess(vault: vault).closedInTrash().folders == ["Trip"])
        }
    }

    @Test func theCSSSnippetsAreWrittenReadListedAndDeletedAndNothingElseInTheirFolder() async throws {
        let env = try await Env()
        try await env.run { client in
            try await prepareFolders(client)
            #expect(try await status(client, mkcol, ".note62/snippets").code < 300)
            for file in [".note62/snippets/wide.css", ".note62/snippets/%C5%A0%C3%AD%C5%99ka.CSS"] {
                #expect(try await put(client, file, "a { color: red; }") == .created, "\(file)")
                try await client.execute(uri: "/dav/" + file, method: .get, headers: basic(readSecret)) {
                    #expect($0.status == .ok && body($0) == "a { color: red; }", "\(file)")
                }
            }
            let names = try await listing(client, ".note62/snippets/")
            #expect(names.contains("/dav/.note62/snippets/wide.css"), "\(names)")
            #expect(try await put(client, ".note62/snippets/wide.css", "b {}") == .noContent)
            #expect(try await status(client, .delete, ".note62/snippets/wide.css").code < 300)
            #expect(try await status(client, .get, ".note62/snippets/wide.css") == .notFound)

            for path in [
                ".note62/snippets/readme.txt", ".note62/snippets/.hidden.css", ".note62/snippets/.css",
                ".note62/snippets/sub/x.css", ".note62/Snippets/x.css", ".note62/snippets/x.css/y.css",
            ] {
                #expect(try await put(client, path) == .forbidden, "\(path)")
            }
            #expect(try await status(client, .delete, ".note62/snippets") == .forbidden)
            #expect(try await status(client, mkcol, ".note62/snippets/sub") == .forbidden)
        }
    }

    @Test func aCSSSnippetCanBeRenamedAlsoByCaseButNothingElseInTheMetadataFolderMoves() async throws {
        let env = try await Env()
        try await env.run { client in
            try await prepareFolders(client)
            #expect(try await status(client, mkcol, ".note62/snippets").code < 300)
            _ = try await put(client, ".note62/snippets/wide.css", "a {}")
            _ = try await put(client, ".note62/lock-keys/abc.json")
            func rename(_ from: String, _ to: String) async throws -> HTTPResponse.Status {
                try await status(client, move, from, extra: [(.destination, "/dav/" + to), (.overwrite, "F")])
            }
            #expect(try await rename(".note62/snippets/wide.css", ".note62/snippets/Wide.css").code < 300)
            #expect(try await status(client, .get, ".note62/snippets/Wide.css") == .ok)
            #expect(try await rename(".note62/snippets/Wide.css", ".note62/snippets/narrow.css").code < 300)
            #expect(try await status(client, .get, ".note62/snippets/narrow.css") == .ok)
            // Out of the folder, into it from outside, to a name that is no snippet, a key file: all refused.
            for (from, to) in [
                (".note62/snippets/narrow.css", "x.css"), ("Ostatn%C3%AD.md", ".note62/snippets/x.css"),
                (".note62/snippets/narrow.css", ".note62/snippets/x.txt"),
                (".note62/snippets/narrow.css", ".note62/lock-keys/x.json"),
                (".note62/lock-keys/abc.json", ".note62/snippets/x.css"),
            ] {
                let response = try await rename(from, to)
                #expect(response == .forbidden || response == .notFound, "\(from) -> \(to)")
            }
        }
    }

    @Test func listingsShowOnlyTheLockState() async throws {
        let env = try await Env()
        try await env.run { client in
            try await prepareFolders(client)
            _ = try await put(client, ".note62/lock-keys/abc.json")
            _ = try await put(client, ".note62/locked.json")
            try Env.write(env.root, ".note62/settings.json", "{}")
            try Env.write(env.root, ".note62/lock-erased/x.n62lock", "x")
            try Env.write(env.root, ".note62/lock-pending/x.json", "{}")
            try Env.write(env.root, ".note62/lock-keys/not a name.json", "x")
            try Env.write(env.root, ".note62/lock-keys/.hidden.json", "x")

            let root = try await listing(client, "")
            #expect(root.contains("/dav/.note62/") || root.contains("/dav/.note62"), "\(root)")
            let metadata = try await listing(client, ".note62/")
            let names = Set(metadata.map { $0.replacingOccurrences(of: "/dav/.note62/", with: "") })
            #expect(names.contains("locked.json") && names.contains("lock-keys/"), "\(metadata)")
            #expect(!names.contains("settings.json") && !names.contains("vault.json"))
            #expect(!names.contains { $0.hasPrefix("lock-erased") || $0.hasPrefix("lock-pending") })
            let keys = try await listing(client, ".note62/lock-keys/")
            #expect(keys.contains("/dav/.note62/lock-keys/abc.json"))
            #expect(!keys.contains { $0.contains("not a name") || $0.contains(".hidden") })
        }
    }

    @Test func everythingElseBelowTheMetadataFolderStaysRejected() async throws {
        let env = try await Env()
        try await env.run { client in
            try await prepareFolders(client)
            try Env.write(env.root, ".note62/lock-erased/x.n62lock", "x")
            let refused = [
                ".note62/vault.json", ".note62/settings.json", ".note62/x.json", ".note62/lock-erased/x.json",
                ".note62/lock-pending/x.json", ".note62/lock-journal/x.txt", ".note62/lock-journal/x",
                ".note62/lock-journal/sub/x.json", ".note62/lock-journal/acks/sub/x.json",
                ".note62/lock-keys/.x.json", ".note62/lock-keys/a b.json", ".note62/lock-keys/a/b.json",
                ".note62/locked.json/x.json", ".note62/locked-folders/x.json.tmp", ".note62/.json",
                ".Note62/lock-keys/x.json", ".note62/Lock-Keys/x.json", ".note62/LOCKED.json",
            ]
            for path in refused {
                #expect(try await put(client, path) == .forbidden, "\(path)")
            }
            for path in [".note62/vault.json", ".note62/settings.json", ".note62/lock-erased/x.n62lock"] {
                #expect(try await status(client, .get, path) == .notFound, "\(path)")
                #expect(try await status(client, .delete, path) == .notFound, "\(path)")
            }
            #expect(FileManager.default.fileExists(atPath: env.root.appendingPathComponent(".note62/vault.json").path))
            #expect(try await status(client, mkcol, ".note62/lock-erased") == .forbidden)
            #expect(try await status(client, mkcol, ".note62/lock-journal/sub") == .forbidden)
        }
    }

    @Test func theFoldersOfTheLockStateCannotBeDeletedMovedOrReplaced() async throws {
        let env = try await Env()
        try await env.run { client in
            try await prepareFolders(client)
            _ = try await put(client, ".note62/lock-keys/abc.json")
            for folder in [".note62", ".note62/", ".note62/lock-keys", ".note62/lock-journal/acks"] {
                #expect(try await status(client, .delete, folder) == .forbidden, "\(folder)")
            }
            // A file over a folder, a note into the metadata, a file out of it, a folder onto it: all refused.
            #expect(try await put(client, ".note62/lock-keys") == .forbidden)
            #expect(try await put(client, ".note62") == .forbidden)
            for (from, to) in [
                ("Ostatn%C3%AD.md", ".note62/lock-keys/x.json"), ("Ostatn%C3%AD.md", ".note62/locked.json"),
                (".note62/lock-keys/abc.json", "x.md"), (".note62/lock-keys/abc.json", ".note62/lock-keys/y.json"),
                ("Ostatn%C3%AD.md", ".note62/lock-keys"),
            ] {
                let response = try await status(
                    client, move, from, extra: [(.destination, "/dav/" + to), (.overwrite, "T")])
                #expect(response == .forbidden || response == .notFound, "\(from) -> \(to)")
            }
            #expect(try await status(client, .get, ".note62/lock-keys/abc.json") == .ok)
            #expect(try await status(client, .get, "Ostatn%C3%AD.md") == .ok)
        }
    }

    @Test func aConfiguredExclusionStillHidesTheLockState() async throws {
        let env = try await Env(adjust: { $0.excludedFolders.append(".note62/lock-keys") })
        try await env.run { client in
            let journal = try await status(client, mkcol, ".note62/lock-journal")
            let keys = try await status(client, mkcol, ".note62/lock-keys")
            #expect(journal.code < 300 && keys == .forbidden)
            #expect(try await put(client, ".note62/lock-keys/abc.json") == .forbidden)
            #expect(try await put(client, ".note62/lock-journal/a.json") == .created)
        }
    }
}
