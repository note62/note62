import Foundation
import HTTPTypes
import Hummingbird
import HummingbirdTesting
import Testing

@testable import Note62dKit

/// A pipe, a link or a device in the vault must never hold a thread of the server: opening a pipe for reading waits
/// for a writer for ever. Every test has a time limit, so a hang is a failure and not a stuck run.
struct DAVSpecialFilesTests {
    private func makePipe(at url: URL) throws {
        guard mkfifo(url.path, 0o600) == 0 else { throw CocoaError(.fileWriteUnknown) }
    }

    @Test(.timeLimit(.minutes(1))) func aPipeIsNotOpenedAndALinkIsNotFollowed() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(
            "special-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let regular = folder.appendingPathComponent("a.md")
        try Data("text".utf8).write(to: regular)
        let pipe = folder.appendingPathComponent("pipe.md")
        try makePipe(at: pipe)
        let link = folder.appendingPathComponent("link.md")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: regular)

        let handle = try #require(DAVStore.openRegular(regular))
        let content = try handle.readToEnd()
        try handle.close()
        #expect(content == Data("text".utf8))
        #expect(DAVStore.openRegular(pipe) == nil)
        #expect(DAVStore.openRegular(link) == nil)
        #expect(DAVStore.openRegular(folder.appendingPathComponent("missing.md")) == nil)
    }

    @Test(.timeLimit(.minutes(1))) func aPipeInTheVaultIsNotFoundAndNotListed() async throws {
        let env = try await Env()
        try makePipe(at: env.root.appendingPathComponent("Pipe.md"))
        try await env.run { client in
            let read = try await client.execute(
                uri: "/dav/Pipe.md", method: .get, headers: headers(readSecret)
            ) { $0 }
            #expect(read.status == .notFound)
            let listing = try await client.execute(
                uri: "/dav/", method: propfind, headers: headers(readSecret, [(.depth, "1")])
            ) { $0 }
            #expect(!body(listing).contains("Pipe.md"))
            #expect(body(listing).contains("Ostatn%C3%AD.md"))
        }
    }
}
