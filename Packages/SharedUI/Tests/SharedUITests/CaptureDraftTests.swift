import Foundation
import LockKit
import SyncKit
import Testing
import VaultKit

@testable import SharedUI

/// The draft of the capture sheets on the device (#1265). Synthetic data only.
@MainActor @Suite struct CaptureDraftTests {
    private let support: TempFolder
    private let folder: TempFolder

    init() throws {
        support = try TempFolder()
        folder = try TempFolder()
    }

    private func open() async throws -> VaultSession {
        let session = VaultSession(vault: try Vault.open(at: folder.url), watcherBackend: .polling(interval: 3600))
        await session.start()
        return session
    }

    private func model(_ session: VaultSession, seal: CaptureDraftSeal = .plain) -> QuickCaptureModel {
        let model = QuickCaptureModel(
            session: session, titles: .init(quickNote: "Quick note", photo: "Photo", scan: "Scan"),
            drafts: CaptureDraftStore(applicationSupport: support.url, vaultID: session.vault.id),
            draftDelay: .seconds(3600))
        model.draftSeal = { seal }
        return model
    }

    private func stored(_ session: VaultSession) -> Data? {
        try? Data(contentsOf: CaptureDraftStore(applicationSupport: support.url, vaultID: session.vault.id).file)
    }

    private func type(_ text: String, _ kind: QuickCaptureModel.TextKind, in model: QuickCaptureModel) async {
        model.beginText(kind)
        model.draft = text
        await model.persistDraft()
    }

    @Test(.timeLimit(.minutes(1)), arguments: [QuickCaptureModel.TextKind.inbox, .task])
    func theTextComesBackInItsSheet(kind: QuickCaptureModel.TextKind) async throws {
        let session = try await open()
        defer { session.stop() }
        await type("draft-text", kind, in: model(session))

        let next = model(session)
        await next.restoreDraft()

        #expect(next.textKind == kind)
        #expect(next.draft == "draft-text")
        #expect(session.root.item(at: "Inbox") == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func typingStoresAfterAPause() async throws {
        let session = try await open()
        defer { session.stop() }
        let model = QuickCaptureModel(
            session: session, titles: .init(quickNote: "Quick note", photo: "Photo", scan: "Scan"),
            drafts: CaptureDraftStore(applicationSupport: support.url, vaultID: session.vault.id),
            draftDelay: .milliseconds(10))
        model.beginText(.inbox)
        model.draft = "draft-text"
        #expect(await eventually { stored(session) != nil })
    }

    @Test(.timeLimit(.minutes(1)))
    func cancellingSavingAndErasingDeleteTheDraft() async throws {
        let session = try await open()
        defer { session.stop() }
        let model = model(session)

        await type("draft-text", .inbox, in: model)
        model.cancelText()
        #expect(stored(session) == nil)

        await type("draft-text", .inbox, in: model)
        await model.submitText()
        #expect(model.textKind == nil)
        #expect(stored(session) == nil)

        await type("draft-text", .task, in: model)
        model.draft = ""
        await model.persistDraft()
        #expect(stored(session) == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func eachVaultHasItsOwnDraft() async throws {
        let first = try await open()
        let other = try TempFolder()
        let second = VaultSession(vault: try Vault.open(at: other.url), watcherBackend: .polling(interval: 3600))
        await second.start()
        defer {
            first.stop()
            second.stop()
        }
        await type("of the first", .inbox, in: model(first))

        let elsewhere = model(second)
        await elsewhere.restoreDraft()
        #expect(elsewhere.textKind == nil)
        let back = model(first)
        await back.restoreDraft()
        #expect(back.draft == "of the first")
    }

    @Test(.timeLimit(.minutes(1)))
    func anEncryptedVaultStoresOnlyCiphertext() async throws {
        let session = try await open()
        defer { session.stop() }
        let key = try VaultKey.generate()
        await type("draft-text", .inbox, in: model(session, seal: .key(key)))

        let data = try #require(stored(session))
        #expect(data.range(of: Data("draft-text".utf8)) == nil)
        let without = model(session, seal: .unavailable)
        await without.restoreDraft()
        #expect(without.textKind == nil)
        let wrong = model(session, seal: .key(try VaultKey.generate()))
        await wrong.restoreDraft()
        #expect(wrong.textKind == nil)
        let back = model(session, seal: .key(key))
        await back.restoreDraft()
        #expect(back.draft == "draft-text")
    }

    @Test(.timeLimit(.minutes(1)))
    func aDraftThatWaitsForItsKeyIsTriedAgain() async throws {
        let session = try await open()
        defer { session.stop() }
        let key = try VaultKey.generate()
        await type("draft-text", .inbox, in: model(session, seal: .key(key)))

        let waiting = model(session, seal: .unavailable)
        #expect(await !waiting.restoreDraft())
        waiting.draftSeal = { .key(key) }
        #expect(await waiting.restoreDraft())
        #expect(waiting.draft == "draft-text")
    }

    @Test(.timeLimit(.minutes(1)))
    func cancellingAnotherCaptureLeavesADraftThatWaitsForItsKey() async throws {
        let session = try await open()
        defer { session.stop() }
        let key = try VaultKey.generate()
        await type("draft-text", .inbox, in: model(session, seal: .key(key)))

        let other = model(session, seal: .unavailable)
        await other.beginTextFromOutside(.task)
        #expect(other.textKind == .task)
        await other.persistDraft()
        other.cancelText()
        // The same from the button of the app, which does not look for a draft.
        other.beginText(.inbox)
        other.cancelText()

        let back = model(session, seal: .key(key))
        #expect(await back.restoreDraft())
        #expect(back.draft == "draft-text")
    }

    @Test(.timeLimit(.minutes(1)))
    func aNewTextDoesNotOverwriteADraftThatWaits() async throws {
        let session = try await open()
        defer { session.stop() }
        let key = try VaultKey.generate()
        await type("first", .inbox, in: model(session, seal: .key(key)))
        // The key has arrived, but the waiting draft was not restored before the person started another one.
        await type("second", .task, in: model(session, seal: .key(key)))

        let back = model(session, seal: .key(key))
        #expect(await !back.restoreDraft())
        #expect(back.draft == "first")
        back.cancelText()
        #expect(await back.restoreDraft())
        #expect(back.draft == "second")
    }

    @Test(.timeLimit(.minutes(1)))
    func theDraftOfAnOpenSheetIsNotTakenByAnotherWindow() async throws {
        let session = try await open()
        defer { session.stop() }
        let first = model(session)
        await type("draft-text", .inbox, in: first)

        let second = model(session)
        await second.beginTextFromOutside(.task)
        #expect(second.textKind == .task && second.draft.isEmpty)
        second.cancelText()
        #expect(stored(session) != nil)
        #expect(first.draft == "draft-text")
    }

    /// The app tries again whenever the capture becomes idle, so the next draft follows the closed sheet.
    @Test(.timeLimit(.minutes(1)))
    func theNextDraftOpensOnceNothingElseIsOpen() async throws {
        let session = try await open()
        defer { session.stop() }
        await type("first", .inbox, in: model(session))
        await type("second", .task, in: model(session))
        let host = QuickCaptureHost { session in
            let pending = FileManager.default.temporaryDirectory
                .appendingPathComponent("voice-\(UUID().uuidString)", isDirectory: true)
            return (
                model(session),
                VoiceNoteModel(
                    session: session, recorder: SilentRecorder(), transcriber: SilentTranscriber(),
                    pendingDirectory: pending, title: "Voice", locale: Locale(identifier: "en_US"))
            )
        }
        let text = host.station(for: session).text

        #expect(await !host.restoreDraftWhenIdle())
        #expect(text.draft == "first")
        text.draft = "typed"
        #expect(await !host.restoreDraftWhenIdle())
        #expect(text.draft == "typed")
        text.cancelText()
        host.isScanning = true
        #expect(await !host.restoreDraftWhenIdle())
        #expect(text.textKind == nil)
        host.isScanning = false
        #expect(await host.restoreDraftWhenIdle())
        #expect(text.draft == "second")
    }

    @Test(.timeLimit(.minutes(1)), arguments: [true, false])
    func aReadableDraftDoesNotStayOnceTheVaultIsEncrypted(hasKey: Bool) async throws {
        let session = try await open()
        defer { session.stop() }
        await type("draft-text", .inbox, in: model(session))

        let later = model(session, seal: hasKey ? .key(try VaultKey.generate()) : .unavailable)
        #expect(await later.restoreDraft())

        #expect(later.draft == "draft-text")
        #expect(stored(session)?.range(of: Data("draft-text".utf8)) == nil)
        #expect((stored(session) != nil) == hasKey)
    }

    @Test(.timeLimit(.minutes(1)))
    func withoutTheKeyNothingIsStored() async throws {
        let session = try await open()
        defer { session.stop() }
        await type("draft-text", .inbox, in: model(session, seal: .unavailable))
        #expect(stored(session) == nil)

        // A readable draft of before the vault was encrypted goes too.
        await type("draft-text", .inbox, in: model(session))
        await type("draft-text", .inbox, in: model(session, seal: .unavailable))
        #expect(stored(session) == nil)
    }

    @Test(.timeLimit(.minutes(1)), arguments: ["Inbox", "Tasks"])
    func aProtectedTargetStoresNothingAndDeletesTheDraft(protected: String) async throws {
        let session = try await open()
        defer { session.stop() }
        let model = model(session)
        await type("draft-text", .task, in: model)
        #expect(stored(session) != nil)

        if protected == "Inbox" {
            try folder.write("Inbox/.keep", "")
            try LockedFolderStorage(vaultRoot: folder.url).mark("Inbox")
        } else {
            try folder.writeBytes("Inbox/Tasks.md.n62lock", Array("synthetic".utf8))
        }
        let later = self.model(session)
        await later.restoreDraft()
        #expect(later.textKind == nil)
        #expect(stored(session) == nil)
        await model.persistDraft()
        #expect(stored(session) == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func removingAVaultFromTheListDeletesItsDraft() async throws {
        let session = try await open()
        defer { session.stop() }
        await type("draft-text", .inbox, in: model(session))
        let app = AppModel(
            store: InMemoryVaultStore(), bookmarks: FakeBookmarks().service,
            welcomeNote: { WelcomeNote(fileName: "Welcome.md", text: "") }, applicationSupport: support.url)

        app.forget(RecentVault(id: session.vault.id, name: "synthetic", bookmark: Data(), lastOpened: Date()))

        #expect(stored(session) == nil)
    }
}
