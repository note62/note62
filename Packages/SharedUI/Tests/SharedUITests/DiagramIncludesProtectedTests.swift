import Foundation
import LockKit
import PreviewKit
import Testing
import VaultKit

@testable import SharedUI

/// `!include` of a protected file (docs/16): read decrypted in memory while unlocked, never revealed while locked, and
/// never read as text under its protected name.
@MainActor
@Suite struct DiagramIncludesProtectedTests {
    private let common = "skinparam backgroundColor #112233"

    private func vault() async throws -> (TempFolder, VaultSession) {
        let folder = try TempFolder()
        try folder.write("Docs/common.puml", common)
        try folder.write("Secret.md", "# S\n\n```plantuml\n!include Docs/common.puml\nA -> B\n```\n")
        let session = try await makeLockSession(folder, services: lockServices())
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        let key = try session.locks.publicKey()
        _ = try AttachmentProtection.encryptInPlace(
            vault: session.vault, path: "Docs/common.puml", key: key, session: session.locks.currentSession
        ).get()
        return (folder, session)
    }

    private let text = "```plantuml\n!include Docs/common.puml\nA -> B\n```\n"

    @Test func anUnlockedSessionReadsTheProtectedFileDecrypted() async throws {
        let (folder, session) = try await vault()
        defer { session.stop() }
        #expect(folder.exists("Docs/common.puml.n62lock") && !folder.exists("Docs/common.puml"))
        let includes = await session.diagramIncludes(in: text, notePath: "Secret.md")
        #expect(includes[line: "!include Docs/common.puml"]?.text == common)
    }

    @Test func aLockedSessionRevealsNothingOfTheProtectedFile() async throws {
        let (_, session) = try await vault()
        defer { session.stop() }
        _ = session.locks.lock()
        let includes = await session.diagramIncludes(in: text, notePath: "Secret.md")
        let answer = try #require(includes[line: "!include Docs/common.puml"])
        #expect(answer.text == nil && answer.error != nil, "an error is shown, not the content")
        #expect(!(answer.error ?? "").contains("112233"))
    }

    @Test func theProtectedNameIsNeverReadAsText() async throws {
        let (_, session) = try await vault()
        defer { session.stop() }
        let direct = "```plantuml\n!include Docs/common.puml.n62lock\nA -> B\n```\n"
        let includes = await session.diagramIncludes(in: direct, notePath: "Secret.md")
        let answer = try #require(includes[line: "!include Docs/common.puml.n62lock"])
        #expect(answer.text == nil, "the container is not text of a diagram")
    }
}
