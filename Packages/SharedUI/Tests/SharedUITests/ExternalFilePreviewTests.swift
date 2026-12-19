import Foundation
import Testing

@testable import PreviewKit
@testable import SharedUI

/// The preview of a file from outside the vault shows its text at the first display (issue #820): the preview is
/// isolated and given the text in one go, as the card does when its tab is created.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(3))) struct ExternalFilePreviewTests {
    private func pageText(_ host: PreviewHost) async -> String {
        let value = try? await host.controller.callJS("return document.body.innerText")
        return value as? String ?? ""
    }

    /// Waits until the page shows `marker` and is visible; `false` when it does not within the time.
    private func waitForText(_ marker: String, in host: PreviewHost) async -> Bool {
        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline {
            if host.controller.isReady, host.controller.isRevealed, await pageText(host).contains(marker) {
                return true
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return false
    }

    @Test func isolatedPreviewShowsTheTextAtTheFirstDisplay() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("n62-820-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let host = PreviewHost()
        host.isolate(true, readingFrom: folder)
        host.show(text: "# Readme\n\nFirstDisplayMarker\n", path: "README.md")
        #expect(await waitForText("FirstDisplayMarker", in: host))
    }

    /// The cause of the empty preview: the isolation of a page that has no document yet loaded it a second time while
    /// the first load and the first render were on their way, and the render raced the reload.
    @Test func isolatingAFreshPageDoesNotLoadItAgain() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("n62-820-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let host = PreviewHost()
        host.isolate(true, readingFrom: folder)
        host.show(text: "FirstDisplayMarker\n", path: "README.md")
        #expect(await waitForText("FirstDisplayMarker", in: host))
        #expect(host.controller.loadCount == 1)
    }

    @Test func isolatedPreviewShowsTheTextAfterANoteOfTheVault() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("n62-820-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let host = PreviewHost()
        host.show(text: "VaultNote\n", path: "README.md")
        #expect(await waitForText("VaultNote", in: host))
        host.isolate(true, readingFrom: folder)
        host.show(text: "ExternalMarker\n", path: "README.md")
        #expect(await waitForText("ExternalMarker", in: host))
    }

    /// The note of the vault had links (the isolation clears them, which renders the old text again) and the file is
    /// shown at once, without waiting for that render.
    @Test func isolatedPreviewShowsTheTextAfterANoteWithLinks() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("n62-820-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let host = PreviewHost()
        host.show(text: "[[Other]] VaultNote\n", path: "Vault.md")
        host.controller.environment.links = ["Other": PreviewLinkTarget(path: "Other.md")]
        #expect(await waitForText("VaultNote", in: host))
        host.isolate(true, readingFrom: folder)
        host.show(text: "ExternalMarker\n", path: "README.md")
        #expect(await waitForText("ExternalMarker", in: host))
    }

    @Test func isolatedPreviewShowsANewTextAfterAnotherFile() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("n62-820-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let host = PreviewHost()
        host.isolate(true, readingFrom: folder)
        host.show(text: "First\n", path: "A.md")
        #expect(await waitForText("First", in: host))
        let other = folder.appendingPathComponent("sub")
        host.isolate(true, readingFrom: other)
        host.show(text: "SecondMarker\n", path: "B.md")
        #expect(await waitForText("SecondMarker", in: host))
    }
}
