import Foundation
import LockKit
import Testing
import VaultKit

@testable import SharedUI

private let epoch = Date(timeIntervalSince1970: 1_797_152_700)  // 2026-12-13 09:05:00 UTC

/// 2026-12-13 09:05 in the time zone of the machine (the names of attachments use it).
private let moment: Date = {
    var parts = DateComponents()
    parts.year = 2026
    parts.month = 12
    parts.day = 13
    parts.hour = 9
    parts.minute = 5
    return Calendar.gregorianLocal.date(from: parts) ?? Date()
}()

@Suite struct VoiceNoteRulesTests {
    @Test func pendingFileNameIsStampedInUTC() {
        #expect(VoiceNote.pendingFileName(for: epoch) == "Recording-20261213-090500.m4a")
        #expect(VoiceNote.isPending(fileName: "Recording-20261213-090500.m4a"))
        #expect(!VoiceNote.isPending(fileName: "Recording-1.mp3"))
        #expect(!VoiceNote.isPending(fileName: "Note.m4a"))
    }

    @Test func noteTextHasTheLinkAndTheTranscriptUnderIt() {
        #expect(VoiceNote.noteText(links: ["![[a.m4a]]"], transcript: "Hello there") == "![[a.m4a]]\n\nHello there\n")
        #expect(VoiceNote.noteText(links: ["![[a.m4a]]"], transcript: nil) == "![[a.m4a]]\n")
        #expect(VoiceNote.noteText(links: ["![[a.m4a]]"], transcript: " \n ") == "![[a.m4a]]\n")
    }

    @Test func titleIsTheFirstLineOfTheTranscript() {
        #expect(VoiceNote.title(transcript: "Buy milk. Then eggs.", fallback: "Voice note") == "Buy milk. Then eggs.")
        #expect(VoiceNote.title(transcript: nil, fallback: "Voice note") == "Voice note")
        #expect(VoiceNote.title(transcript: "  ", fallback: "Voice note") == "Voice note")
    }

    @Test func localeFollowsTheFirstLanguageOfTheDevice() {
        #expect(VoiceNote.locale(preferredLanguages: ["cs-CZ", "en-US"]).language.languageCode?.identifier == "cs")
        #expect(VoiceNote.locale(preferredLanguages: [], fallback: Locale(identifier: "de_DE")).identifier == "de_DE")
    }

    @Test func clockShowsMinutesAndSeconds() {
        #expect(VoiceNote.clock(0) == "0:00")
        #expect(VoiceNote.clock(65.9) == "1:05")
        #expect(VoiceNote.clock(-3) == "0:00")
    }
}

@MainActor private final class FakeRecorder: VoiceRecording {
    var allowed = true
    var startError: (any Error)?
    var usable = true
    var bytes = Data([1, 2, 3, 4])
    var currentTime: TimeInterval = 0
    var onInterruption: (@MainActor () -> Void)?
    private(set) var started: URL?
    private(set) var cancelled = false

    func requestMicrophone() async -> Bool { allowed }

    func start(at url: URL) throws {
        if let startError { throw startError }
        try bytes.write(to: url)
        started = url
    }

    func stop() -> Bool { usable }
    func cancel() { cancelled = true }
}

private final class FakeTranscriber: VoiceTranscribing, @unchecked Sendable {
    var authorized = true
    var availability = TranscriptionAvailability.available
    var result: Result<String, any Error> = .success("Buy milk")
    private(set) var asked: [String] = []

    func requestAuthorization() async -> Bool { authorized }
    func availability(for locale: Locale) -> TranscriptionAvailability { availability }

    func transcribe(_ file: URL, locale: Locale) async throws -> String {
        asked.append(locale.identifier)
        return try result.get()
    }
}

private struct Boom: Error {}

@MainActor @Suite struct VoiceNoteModelTests {
    private struct Rig {
        let vault: TempFolder
        let pending: TempFolder
        let session: VaultSession
        let recorder: FakeRecorder
        let transcriber: FakeTranscriber
        let model: VoiceNoteModel
    }

    private func make(prepare: (TempFolder) throws -> Void = { _ in }) async throws -> Rig {
        let vault = try TempFolder()
        try prepare(vault)
        let pending = try TempFolder()
        let session = try await makeSession(vault)
        session.now = { moment }
        let recorder = FakeRecorder()
        let transcriber = FakeTranscriber()
        let model = VoiceNoteModel(
            session: session, recorder: recorder, transcriber: transcriber,
            pendingDirectory: pending.url.appendingPathComponent("pending"), title: "Voice note",
            locale: Locale(identifier: "cs_CZ"), now: { moment })
        return Rig(
            vault: vault, pending: pending, session: session, recorder: recorder, transcriber: transcriber,
            model: model)
    }

    private func pendingNames(_ rig: Rig) -> [String] {
        let url = rig.pending.url.appendingPathComponent("pending")
        return ((try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []).sorted()
    }

    private func note(_ rig: Rig, _ path: String) throws -> String {
        try String(contentsOf: rig.vault.url.appendingPathComponent(path), encoding: .utf8)
    }

    @Test func recordingWithATranscriptStoresTheFileAndTheTextUnderTheLink() async throws {
        let rig = try await make()
        defer { rig.session.stop() }
        rig.model.open()
        #expect(rig.model.state == .ready)
        await rig.model.start()
        #expect(rig.model.state == .recording)
        rig.recorder.currentTime = 7
        #expect(rig.model.elapsed == 7)
        await rig.model.stop()
        #expect(rig.model.state == .done(folder: "Inbox"))
        #expect(rig.model.notice == nil)
        #expect(rig.model.saved == "Inbox")
        #expect(rig.transcriber.asked == ["cs_CZ"])
        let audio = try Data(
            contentsOf: rig.vault.url.appendingPathComponent("Inbox/attachments/Buy milk-2026-12-13-0905.m4a"))
        #expect(audio == rig.recorder.bytes)
        #expect(try note(rig, "Inbox/Buy milk.md") == "![[Buy milk-2026-12-13-0905.m4a]]\n\nBuy milk\n")
        #expect(pendingNames(rig).isEmpty)
    }

    @Test func aRecordingWithoutAvailableTranscriptionIsStoredAlone() async throws {
        let rig = try await make()
        defer { rig.session.stop() }
        rig.transcriber.availability = .unavailable
        rig.model.open()
        await rig.model.start()
        await rig.model.stop()
        #expect(rig.model.state == .done(folder: "Inbox"))
        #expect(rig.model.notice == .languageUnavailable(language: "cs_CZ"))
        #expect(rig.transcriber.asked.isEmpty)
        #expect(try note(rig, "Inbox/Voice note.md") == "![[Voice note-2026-12-13-0905.m4a]]\n")
    }

    @Test func deniedSpeechFailedRecognitionAndSilenceKeepTheRecording() async throws {
        let cases: [(VoiceNoteNotice, (FakeTranscriber) -> Void)] = [
            (.speechDenied, { $0.authorized = false }),
            (.transcriptionFailed, { $0.result = .failure(Boom()) }),
            (.nothingRecognized, { $0.result = .success("  ") }),
        ]
        for (expected, change) in cases {
            let rig = try await make()
            defer { rig.session.stop() }
            change(rig.transcriber)
            rig.model.open()
            await rig.model.start()
            await rig.model.stop()
            #expect(rig.model.state == .done(folder: "Inbox"))
            #expect(rig.model.notice == expected)
            #expect(rig.vault.exists("Inbox/attachments/Voice note-2026-12-13-0905.m4a"))
        }
    }

    @Test func deniedMicrophoneIsAFailureAndRecordsNothing() async throws {
        let rig = try await make()
        defer { rig.session.stop() }
        rig.recorder.allowed = false
        rig.model.open()
        await rig.model.start()
        #expect(rig.model.state == .failed(.microphoneDenied))
        #expect(rig.recorder.started == nil)
        await rig.model.retry()
        #expect(rig.model.state == .failed(.microphoneDenied))
        rig.model.close()
        #expect(rig.model.state == .idle)
    }

    @Test func aRecorderThatCannotStartIsReported() async throws {
        let rig = try await make()
        defer { rig.session.stop() }
        rig.recorder.startError = Boom()
        rig.model.open()
        await rig.model.start()
        guard case .failed(.recordingFailed) = rig.model.state else {
            Issue.record("expected a recording failure, got \(rig.model.state)")
            return
        }
    }

    @Test func discardingThrowsTheRecordingAwayAndGoesBackToReady() async throws {
        let rig = try await make()
        defer { rig.session.stop() }
        rig.model.open()
        await rig.model.start()
        #expect(pendingNames(rig).count == 1)
        rig.model.discard()
        #expect(rig.model.state == .ready)
        #expect(rig.recorder.cancelled)
        #expect(pendingNames(rig).isEmpty)
        #expect(!rig.vault.exists("Inbox"))
    }

    @Test func anInterruptionStoresTheRecordingWithoutATranscript() async throws {
        let rig = try await make()
        defer { rig.session.stop() }
        rig.model.open()
        await rig.model.start()
        await rig.model.interrupt()
        #expect(rig.model.state == .done(folder: "Inbox"))
        #expect(rig.model.notice == .interrupted)
        #expect(rig.transcriber.asked.isEmpty)
        #expect(rig.vault.exists("Inbox/attachments/Voice note-2026-12-13-0905.m4a"))
        #expect(pendingNames(rig).isEmpty)
    }

    @Test func theInterruptionCallbackOfTheRecorderEndsTheRecording() async throws {
        let rig = try await make()
        defer { rig.session.stop() }
        rig.model.open()
        await rig.model.start()
        rig.recorder.onInterruption?()
        #expect(await eventually { rig.model.state == .done(folder: "Inbox") })
        #expect(rig.model.notice == .interrupted)
    }

    @Test func anUnusableRecordingIsAFailureNotAnEmptyAttachment() async throws {
        let rig = try await make()
        defer { rig.session.stop() }
        rig.recorder.usable = false
        rig.model.open()
        await rig.model.start()
        await rig.model.stop()
        guard case .failed(.recordingFailed) = rig.model.state else {
            Issue.record("expected a recording failure, got \(rig.model.state)")
            return
        }
        #expect(!rig.vault.exists("Inbox"))
    }

    @Test func aFailedStoreKeepsTheRecordingAndRetryStoresIt() async throws {
        // `Inbox` is a file, so nothing can be written into it.
        let rig = try await make { try $0.write("Inbox", "not a folder") }
        defer { rig.session.stop() }
        rig.model.open()
        await rig.model.start()
        await rig.model.stop()
        guard case .failed(.storeFailed) = rig.model.state else {
            Issue.record("expected a store failure, got \(rig.model.state)")
            return
        }
        #expect(pendingNames(rig).count == 1)
        #expect(rig.model.saved == nil)
        try rig.vault.remove("Inbox")
        await rig.model.retry()
        #expect(rig.model.state == .done(folder: "Inbox"))
        #expect(try note(rig, "Inbox/Buy milk.md") == "![[Buy milk-2026-12-13-0905.m4a]]\n\nBuy milk\n")
        #expect(pendingNames(rig).isEmpty)
    }

    @Test func aProtectedInboxRefusesBeforeRecording() async throws {
        let rig = try await make { try LockedFolderStorage(vaultRoot: $0.url).mark("Inbox") }
        defer { rig.session.stop() }
        rig.model.open()
        #expect(rig.model.state == .failed(.locked))
        await rig.model.start()
        #expect(rig.recorder.started == nil)
        #expect(!rig.vault.exists("Inbox/attachments"))
    }

    @Test func leftoversOfAnEarlierRunAreStoredAsRecordings() async throws {
        let rig = try await make()
        defer { rig.session.stop() }
        let pending = rig.pending.url.appendingPathComponent("pending")
        try FileManager.default.createDirectory(at: pending, withIntermediateDirectories: true)
        try Data([9, 9]).write(to: pending.appendingPathComponent(VoiceNote.pendingFileName(for: moment)))
        try Data().write(to: pending.appendingPathComponent("Recording-20200101-000000.m4a"))
        try Data([5]).write(to: pending.appendingPathComponent("other.txt"))
        #expect(await rig.model.recoverLeftovers() == 1)
        #expect(rig.model.notice == .recovered)
        #expect(rig.vault.exists("Inbox/attachments/Voice note-2026-12-13-0905.m4a"))
        #expect(pendingNames(rig) == ["other.txt"])
    }

    @Test func aSecondStartWhileRecordingAndStopWhileReadyDoNothing() async throws {
        let rig = try await make()
        defer { rig.session.stop() }
        rig.model.open()
        await rig.model.stop()
        #expect(rig.model.state == .ready)
        await rig.model.start()
        await rig.model.start()
        #expect(rig.model.state == .recording)
        rig.model.close()
        #expect(rig.model.state == .recording)
    }
}
