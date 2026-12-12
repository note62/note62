import Foundation
import Testing

@testable import MCPKit

@Suite struct LockedPayloadTests {
    @Test func aLockedPayloadBehindAByteOrderMarkIsNeitherReadNorRevealed() async throws {
        let payload = "N62LOCK 1\n{\"alg\":\"AES-256-GCM\"}\nc2VrcmV0\n"
        let env = try await Env { root in
            try Data([0xEF, 0xBB, 0xBF] + Array(payload.utf8)).write(to: root.appendingPathComponent("Podvrh.md"))
            try Data("# Plain\n".utf8).write(to: root.appendingPathComponent("Plain.md"))
        }
        let read = await env.call("read_note", ["path": "Podvrh.md"])
        #expect(read.isError && read.text.contains("locked"))
        let access = NoteAccess(configuration: env.configuration)
        #expect(!access.canReveal("Podvrh.md"))
        #expect(access.canReveal("Plain.md"))
    }
}
