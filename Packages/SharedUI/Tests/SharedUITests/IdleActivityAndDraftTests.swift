import Foundation
@_spi(Testing) import LockKit
import Testing
import VaultKit

@testable import SharedUI

/// Activity anywhere in the app postpones the idle lock (docs/16), and a drawing on the canvas survives a switch of
/// the vault (docs/05).
@MainActor @Suite struct IdleActivityAndDraftTests {
    /// A 1×1 PNG with strokes inside.
    private static let drawing = DrawingFile.embedding(
        Data([1, 2, 3]),
        in: Data(
            base64Encoded:
                "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==")!)!

    @Test func activityAnywherePostponesTheIdleLockOfEveryFollowedVault() async throws {
        let clock = TestClock()
        var sessions: [VaultSession] = []
        var folders: [TempFolder] = []
        for _ in 0..<2 {
            let folder = try lockNotesFolder()
            let session = try await makeLockSession(folder, services: lockServices(clock: clock, idle: 300))
            _ = try await session.locks.setUp(password: "pw", withRecovery: false)
            folders.append(folder)
            sessions.append(session)
        }
        defer { sessions.forEach { $0.stop() } }
        let activity = LockActivity()
        sessions.forEach { activity.follow($0.locks) }

        clock.advance(299)
        activity.noted()
        clock.advance(299)
        #expect(sessions.allSatisfy { !$0.locks.tick() })

        activity.unfollow(sessions[1].locks)
        activity.noted()
        clock.advance(2)
        #expect(!sessions[0].locks.tick())
        #expect(sessions[1].locks.tick())
        clock.advance(300)
        #expect(sessions[0].locks.tick())
    }

    @Test func closingTheVaultKeepsTheDrawingOfTheCanvasUntilTheVaultIsShownAgain() async throws {
        let folder = try lockNotesFolder()
        let support = try TempFolder()
        let session = try await makeSession(folder)
        let drafts = DrawingDrafts(applicationSupport: support.url, vaultID: session.vault.id)
        var strokes: Data? = Self.drawing
        let canvas = OpenDrawing(session: session, drafts: drafts, target: "Public.md") { strokes }

        // The draft of a canvas that is there is not taken, by any window.
        canvas.keep()
        #expect(await drafts.recover(into: session, name: "Drawing").isEmpty)

        session.stop()
        // The view of the canvas goes away afterwards and may have nothing left to show.
        strokes = nil
        canvas.close()
        #expect(await drafts.recover(into: session, name: "Drawing").isEmpty)

        let again = try await makeSession(folder)
        defer { again.stop() }
        #expect(await drafts.recover(into: again, name: "Drawing").count == 1)
    }

    @Test func aStoredOrDiscardedDrawingLeavesNoDraft() async throws {
        let folder = try lockNotesFolder()
        let support = try TempFolder()
        let session = try await makeSession(folder)
        let drafts = DrawingDrafts(applicationSupport: support.url, vaultID: session.vault.id)
        let canvas = OpenDrawing(session: session, drafts: drafts, target: "Public.md") { Self.drawing }
        canvas.keep()
        canvas.finish()
        canvas.close()
        session.stop()

        let again = try await makeSession(folder)
        defer { again.stop() }
        #expect(await drafts.recover(into: again, name: "Drawing").isEmpty)
    }

    @Test func closingTheVaultWritesNothingOfAProtectedNote() async throws {
        let folder = try lockNotesFolder()
        let support = try TempFolder()
        let session = try await makeLockSession(folder, services: lockServices())
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        try await session.lockNote("Secret.md")
        try await session.locks.unlock(password: "pw")
        session.open("Secret.md.n62lock")
        #expect(await eventually { session.openNote != nil })
        let drafts = DrawingDrafts(applicationSupport: support.url, vaultID: session.vault.id)
        // A drawing shown in the protected note, stored in the open folder of the attachments.
        let canvas = OpenDrawing(session: session, drafts: drafts, target: "attachments/a.sketch.png") {
            Self.drawing
        }
        session.stop()
        canvas.close()
        #expect(filesContaining("IHDR", below: support.url).isEmpty)
    }
}
