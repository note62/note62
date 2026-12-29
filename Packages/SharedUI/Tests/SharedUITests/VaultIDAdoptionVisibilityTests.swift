import Foundation
import SyncKit
import TasksKit
import Testing
import VaultKit

@testable import SharedUI

/// Secrets that cannot be written while `refuses` is on: the Keychain refuses (a locked device, a missing
/// entitlement).
private final class RefusingCredentials: SyncCredentialStore, @unchecked Sendable {
    let inner: InMemorySyncStores
    private let lock = NSLock()
    private var refusing = true
    var refuses: Bool {
        get { lock.withLock { refusing } }
        set { lock.withLock { refusing = newValue } }
    }

    /// Runs once, at the first write, before it: what the user does while the secrets are being copied.
    private var pending: (@MainActor @Sendable () async -> Void)?
    var beforeWrite: (@MainActor @Sendable () async -> Void)? {
        get { lock.withLock { pending } }
        set { lock.withLock { pending = newValue } }
    }

    init(_ inner: InMemorySyncStores, refuses: Bool = true) {
        self.inner = inner
        refusing = refuses
    }
    func secret(for vault: UUID) async throws -> SyncSecret? { try await inner.secret(for: vault) }
    func setSecret(_ secret: SyncSecret, for vault: UUID) async throws {
        if let hook = beforeWrite {
            beforeWrite = nil
            await hook()
        }
        if refuses { throw CocoaError(.fileWriteNoPermission) }
        try await inner.setSecret(secret, for: vault)
    }
    func removeSecret(for vault: UUID) async throws { try await inner.removeSecret(for: vault) }
    func headerValues(for vault: UUID) async throws -> [String: String] { try await inner.headerValues(for: vault) }
    func setHeaderValues(_ values: [String: String], for vault: UUID) async throws {
        try await inner.setHeaderValues(values, for: vault)
    }
}

/// The adoption of the server's vault ID on a real setup (#1026): a refusal is visible and never closes the window,
/// and a task link from the server's feed opens the note once the Mac has the shared ID.
@MainActor
@Suite struct VaultIDAdoptionVisibilityTests {
    typealias Device = VaultIDAdoptionAppTests.Device

    @Test func aKeychainThatRefusesKeepsTheWindowSaysSoAndTheNextRunAdopts() async throws {
        let device = try await Device()
        let local = device.local
        let credentials = RefusingCredentials(device.secrets)
        let model = device.model(credentials: credentials)
        await model.open(folder: device.folder.url)
        let session = try #require(model.session)
        let sync = try #require(session.sync)
        #expect(await eventually { sync.vaultIDAdoptionIssue != nil })
        guard case .failed(let reason) = sync.vaultIDAdoptionIssue else {
            Issue.record("no failure shown: \(String(describing: sync.vaultIDAdoptionIssue))")
            return
        }
        #expect(reason.contains("NSCocoaErrorDomain"))
        // The window was neither closed nor opened again, and nothing changed.
        #expect(model.session === session && !session.isStopped)
        #expect(session.vault.id == local)
        #expect(try device.manifestID() == local)
        #expect(device.store.recents.map(\.id) == [local])
        #expect(try await device.secrets.secret(for: local) == testSecret)
        #expect(VaultIDAdoption.pending(applicationSupport: device.support.url).isEmpty)

        // The Keychain works again: the next run adopts the ID.
        credentials.refuses = false
        await sync.syncNow()
        #expect(await eventually { model.session?.vault.id == device.server })
        #expect(try device.manifestID() == device.server)
        #expect(model.session?.sync?.vaultIDAdoptionIssue == nil)
        model.shutdown()
    }

    /// Text typed while the secrets were being copied, which cannot be saved, stops the adoption before the window
    /// closes: closing it would lose the text.
    @Test func textTypedDuringTheCopyThatCannotBeSavedKeepsTheWindow() async throws {
        let device = try await Device()
        let credentials = RefusingCredentials(device.secrets, refuses: false)
        let model = device.model(credentials: credentials)
        let typed = Box<OpenNote?>(nil)
        credentials.beforeWrite = { @MainActor in
            guard await eventually({ model.session != nil }), let session = model.session,
                let (note, buffer) = await openForEditing(session, "Local.md")
            else {
                Issue.record("the note did not open")
                return
            }
            buffer.type("typed text\n", in: note)
            // The note cannot be written: a folder took the place of its file.
            let file = device.folder.url.appendingPathComponent("Local.md")
            try? FileManager.default.removeItem(at: file)
            try? FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
            typed.value = note
        }
        await model.open(folder: device.folder.url)
        let session = try #require(model.session)
        #expect(await eventually { session.sync?.vaultIDAdoptionIssue != nil })
        #expect(session.sync?.vaultIDAdoptionIssue == .waiting(.unsavedText))
        #expect(model.session === session && !session.isStopped)
        #expect(session.vault.id == device.local)
        #expect(try device.manifestID() == device.local)
        #expect(typed.value?.editor.isDirty == true)
        #expect(session.openNote === typed.value)
        model.shutdown()
    }

    /// The same for an entry in the field of New Entry on the page of a journal, which is no note yet.
    @Test(.timeLimit(.minutes(1)))
    func anEntryTypedDuringTheCopyKeepsTheWindow() async throws {
        let device = try await Device()
        try device.folder.write("Diary/2026-12-01.md", "Old\n")
        try JournalStore(vault: try Vault.open(at: device.folder.url)).save(JournalSettings(path: "Diary"))
        let credentials = RefusingCredentials(device.secrets, refuses: false)
        let model = device.model(credentials: credentials)
        credentials.beforeWrite = { @MainActor in
            guard await eventually({ model.session != nil }), let session = model.session else { return }
            session.beginJournalEntry(in: "Diary")
            session.journalDraft(in: "Diary")?.text = "typed text"
        }
        await model.open(folder: device.folder.url)
        let session = try #require(model.session)
        #expect(await eventually { session.sync?.vaultIDAdoptionIssue != nil || session.isStopped })
        #expect(session.sync?.vaultIDAdoptionIssue == .waiting(.unsavedText))
        #expect(model.session === session && !session.isStopped)
        #expect(session.journalDraft(in: "Diary")?.text == "typed text")
        model.shutdown()
    }

    @Test func aFailureAfterTheVaultClosedIsShownAndNotRetriedInALoop() async throws {
        let device = try await Device()
        // The journal cannot be written: a file is where its folder goes.
        let note62 = device.support.url.appendingPathComponent("Note62", isDirectory: true)
        try FileManager.default.createDirectory(at: note62, withIntermediateDirectories: true)
        try Data().write(to: note62.appendingPathComponent("vault-id-adoption"))
        let model = device.model()
        await model.open(folder: device.folder.url)
        #expect(await eventually { model.vaultIDAdoption.failed[device.local] != nil && model.session != nil })
        let session = try #require(model.session)
        #expect(await eventually { session.sync?.vaultIDAdoptionIssue != nil })
        guard case .failed = session.sync?.vaultIDAdoptionIssue else {
            Issue.record("no failure shown: \(String(describing: session.sync?.vaultIDAdoptionIssue))")
            return
        }
        #expect(session.vault.id == device.local)
        #expect(try device.manifestID() == device.local)
        // The next run reports the ID again; the vault is not closed again.
        await session.sync?.syncNow()
        #expect(await eventually { session.sync?.isRunning == false && session.sync?.lastRun != nil })
        #expect(model.session === session && !session.isStopped)
        model.shutdown()
    }

    /// The Mac's half of the real sequence: the server has the shared ID (its `vault-id.json`), its feed names the
    /// vault by that ID only, the Mac adopts it at its sync and the link from the feed opens the note.
    @Test func aLinkFromTheFeedOfTheServerOpensTheNoteAfterTheAdoption() async throws {
        let device = try await Device()
        try device.folder.write("Inbox/TODO.md", "---\nid: todo-1\n---\n# TODO\n\n- [ ] Call back @2026-12-18\n")
        let model = device.model(indexLocation: .directory(device.support.url.appendingPathComponent("index")))
        await model.open(folder: device.folder.url)
        #expect(await eventually { model.session?.vault.id == device.server })
        // One folder of the index for both IDs, only here (the app has one for each ID): the index of the closed vault
        // may still hold the database, and the new one opens when it is let go.
        #expect(
            await eventually {
                model.session?.retryIndexing()
                return model.session?.indexState == .ready
            })

        // The feed the way note62d writes it: the ID its clients share.
        let task = try #require(TaskItem.parse(line: "- [ ] Call back @2026-12-18"))
        let feed = ICalExport.generate(
            [ICalTask(id: "t1", noteID: "todo-1", entry: TaskEntry(notePath: "Inbox/TODO.md", task: task))],
            configuration: ICalConfiguration(vaultID: device.server, timeZone: .gmt, variant: .event),
            generatedAt: Date())
        let line = try #require(
            feed.replacingOccurrences(of: "\r\n ", with: "").components(separatedBy: "\r\n")
                .first { $0.hasPrefix("URL:") })
        let url = try #require(URL(string: String(line.dropFirst(4))))
        #expect(NoteLink(url: url)?.vaultID == model.session?.vault.id)
        #expect(NoteLink(url: url)?.noteID == "todo-1")

        let opener = NoteLinkOpener()
        opener.register(model)
        #expect(await opener.open(url: url) == nil)
        #expect(await eventually { model.session?.openNote?.path == "Inbox/TODO.md" })
        model.shutdown()
    }
}
