import Foundation
import Testing

@testable import Note62dKit

#if canImport(Glibc)
import Glibc
#endif

/// An agent with its own file tools can write a name in the other Unicode form (`é` as one code point or as `e` with a
/// combining accent). On Linux that is another folder in the working copy; in the vault it must be the one that is
/// there. On macOS both forms are one folder in the copy already.
struct ACPUnicodeFolderTests {
    private static let forms = [("Caf\u{E9}", "Cafe\u{301}"), ("Cafe\u{301}", "Caf\u{E9}")]

    /// A vault with the folder `disk`, spelled exactly (POSIX: Foundation changes the names on macOS).
    private func makeEnv(_ disk: String) async throws -> Env {
        let env = try await Env.withAgent()
        try #require(mkdir(env.root.path + "/" + disk, 0o755) == 0)
        let file = try #require(fopen(env.root.path + "/" + disk + "/Old.md", "w"))
        fputs("# Old\n", file)
        fclose(file)
        return env
    }

    /// The folders of the vault that are `disk` in any form, by their code points.
    private func folders(_ env: Env, _ disk: String) throws -> [[UInt32]] {
        try FileManager.default.contentsOfDirectory(atPath: env.root.path)
            .filter { $0 == disk }  // `==` of `String` takes both forms for the same
            .map { $0.unicodeScalars.map(\.value) }
    }

    private func notes(_ env: Env, _ disk: String) throws -> [String: String] {
        let folder = env.root.path + "/" + disk
        var result: [String: String] = [:]
        for name in try FileManager.default.contentsOfDirectory(atPath: folder) {
            result[name] = try String(contentsOfFile: folder + "/" + name, encoding: .utf8)
        }
        return result
    }

    @Test(.timeLimit(.minutes(1)), arguments: forms)
    func aNewNoteGoesToTheFolderThatIsThere(_ disk: String, _ typed: String) async throws {
        let env = try await makeEnv(disk)
        try await env.live { port in
            try await connectAgent(port: port) { link in
                try await link.begin()
                try await link.open()
                _ = try await link.prompt("write \(typed)/New.md first")
                #expect(try folders(env, disk) == [disk.unicodeScalars.map(\.value)])
                #expect(try notes(env, disk) == ["Old.md": "# Old\n", "New.md": "first\n"])
                // The note stays the same one for a later change, and for its deletion.
                _ = try await link.prompt("write \(typed)/New.md second")
                #expect(try notes(env, disk) == ["Old.md": "# Old\n", "New.md": "second\n"])
                _ = try await link.prompt("write \(typed)/Other.md other")
                _ = try await link.prompt("delete \(typed)/New.md")
            }
        }
        try await env.sessionsEnded()
        #expect(try folders(env, disk) == [disk.unicodeScalars.map(\.value)])
        #expect(try notes(env, disk) == ["Old.md": "# Old\n", "Other.md": "other\n"])
    }

    @Test(.timeLimit(.minutes(1)), arguments: forms)
    func aChangedNoteIsTheOneThatIsThere(_ disk: String, _ typed: String) async throws {
        let env = try await makeEnv(disk)
        try await env.live { port in
            try await connectAgent(port: port) { link in
                try await link.begin()
                try await link.open()
                _ = try await link.prompt("write \(typed)/Old.md changed")
                _ = try await link.prompt("list")
            }
        }
        try await env.sessionsEnded()
        #expect(try folders(env, disk) == [disk.unicodeScalars.map(\.value)])
        #expect(try notes(env, disk) == ["Old.md": "changed\n"])
    }

    /// The version of the agent that is saved beside a note in conflict goes to the same folder.
    @Test(.timeLimit(.minutes(1)), arguments: forms)
    func aConflictIsSavedInTheFolderThatIsThere(_ disk: String, _ typed: String) async throws {
        let env = try await makeEnv(disk)
        try await env.live { port in
            try await connectAgent(port: port) { link in
                try await link.begin()
                try await link.open()
                let file = try #require(fopen(env.root.path + "/" + disk + "/Old.md", "w"))
                fputs("changed in the vault\n", file)
                fclose(file)
                _ = try await link.prompt("write \(typed)/Old.md of the agent")
            }
        }
        try await env.sessionsEnded()
        #expect(try folders(env, disk) == [disk.unicodeScalars.map(\.value)])
        let found = try notes(env, disk)
        #expect(found["Old.md"] == "changed in the vault\n")
        #expect(found.count == 2 && found.values.contains("of the agent\n"))
    }
}
