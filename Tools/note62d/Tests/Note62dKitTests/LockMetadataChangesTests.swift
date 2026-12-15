import Foundation
import HTTPTypes
import Hummingbird
import HummingbirdTesting
import Testing

@testable import Note62dKit

/// A change made on the server itself (a password change rewrites a key file), not through WebDAV, must reach the
/// clients that follow the log of changes: the watcher leaves `.note62/` out, so `IgnoredPathsMonitor` sees the
/// lock metadata that is served (`LockMetadata`) and nothing else of `.note62/`.
struct LockMetadataChangesTests {
    private func monitor(_ env: Env) -> IgnoredPathsMonitor {
        let service = env.server.services[0]
        return IgnoredPathsMonitor(vault: service.vault, store: service.store, changes: service.changes, interval: 0)
    }

    @Test func aLocalChangeOfTheLockMetadataReachesTheLogAndTheFolderVersions() async throws {
        let env = try await Env()
        let service = env.server.services[0]
        let monitor = monitor(env)
        try Env.write(env.root, ".note62/lock-keys/k.json", "{\"v\":1}")
        try Env.write(env.root, ".note62/settings.json", "{}")
        await monitor.refresh()  // the first look takes the picture
        let cursor = await service.changes.cursor
        let folder = [".note62", "lock-keys"]
        let before = service.store.folderVersions.etag(of: folder, own: "x")
        try Env.write(env.root, ".note62/lock-keys/k.json", "{\"v\":2, \"longer\":true}")
        try Env.write(env.root, ".note62/locked.json", "{\"version\":1}")
        try Env.write(env.root, ".note62/settings.json", "{\"changed\":true}")
        await monitor.refresh()
        let answer = await service.changes.changes(since: cursor)
        #expect(!answer.reset)
        #expect(Set(answer.paths).isSuperset(of: [".note62/lock-keys/k.json", ".note62/locked.json"]))
        #expect(!answer.paths.contains(".note62/settings.json"), "the other files of .note62/ stay hidden")
        #expect(service.store.folderVersions.etag(of: folder, own: "x") != before)
    }

    @Test func theChangesRequestNamesALocalChangeOfTheLockMetadata() async throws {
        let env = try await Env()
        try Env.write(env.root, ".note62/lock-keys/k.json", "{\"v\":1}")
        try await env.run { client in
            func ask(_ since: String?) async throws -> (String, [String]) {
                let query =
                    since.map { "?since=" + $0.addingPercentEncoding(withAllowedCharacters: .alphanumerics)! } ?? ""
                let value = try await client.execute(
                    uri: "/dav/.note62d/changes" + query, method: .get, headers: headers(writeSecret)
                ) { json($0) }
                let object = try #require(value)
                let paths = (object["paths"]?.arrayValue ?? []).compactMap(\.stringValue)
                return (object["cursor"]?.stringValue ?? "", paths)
            }
            let first = try await ask(nil)
            try Env.write(env.root, ".note62/lock-keys/k.json", "{\"v\":2, \"password\":\"changed\"}")
            try await Task.sleep(for: .seconds(1.2))
            let second = try await ask(first.0)
            #expect(second.1.contains(".note62/lock-keys/k.json"))
        }
    }
}
