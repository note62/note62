import Foundation
import Observation

/// The state of the voice note (docs/09, "Rychlé zachycení") of the "+" of the phone: ready, recording, saving,
/// done or failed. The recorder and the recognizer are behind protocols, so the whole flow is tested without a
/// microphone. The rule that matters is the one of the other captures: nothing is lost. A recording is a file in
/// ``pendingDirectory`` from the first second; it is deleted only after the vault stored it, and a recording that
/// could not be stored stays there and is stored by ``recoverLeftovers()`` at the next start. The directory
/// belongs to one vault (the app gives every vault its own), so a recording is only ever stored where it was made.
@MainActor @Observable
public final class VoiceNoteModel {
    /// Where the flow is (`idle`: the sheet is closed).
    public enum State: Equatable, Sendable {
        case idle
        case ready
        case recording
        /// Storing the recording; `transcribing` while the speech is turned into text.
        case saving(transcribing: Bool)
        /// Stored in the folder with this name.
        case done(folder: String)
        case failed(VoiceNoteIssue)
    }

    public private(set) var state = State.idle
    /// Why the note has no transcript (set when it was stored without one); cleared by the next recording.
    public private(set) var notice: VoiceNoteNotice?
    /// The name of the folder the last recording was stored to.
    public private(set) var saved: String?

    /// The files some model is recording to or storing right now (the phone has a model in every tab): a
    /// recovery never takes them.
    private static var claimed = Set<String>()

    let session: VaultSession
    private let recorder: any VoiceRecording
    private let transcriber: any VoiceTranscribing
    private let pendingDirectory: URL
    private let fallbackTitle: String
    private let locale: Locale
    private let now: @Sendable () -> Date
    private let makeID: @Sendable () -> String
    /// The file of the current recording, kept until it is stored.
    private var file: URL?
    private var transcript: String?
    private var speechAllowed = false
    /// The recognition in progress, so leaving the app can cancel it.
    private var recognition: Task<String, any Error>?
    /// Counts the recordings and interruptions: a flow that was overtaken (the recording was stored by an
    /// interruption meanwhile) sees another number when it resumes and stores nothing.
    private var generation = 0

    public init(
        session: VaultSession, recorder: any VoiceRecording, transcriber: any VoiceTranscribing,
        pendingDirectory: URL, title: String, locale: Locale, now: @escaping @Sendable () -> Date = { Date() },
        makeID: @escaping @Sendable () -> String = { String(UUID().uuidString.prefix(8)) }
    ) {
        self.session = session
        self.recorder = recorder
        self.transcriber = transcriber
        self.pendingDirectory = pendingDirectory
        self.fallbackTitle = title
        self.locale = locale
        self.now = now
        self.makeID = makeID
        recorder.onInterruption = { [weak self] in
            guard let self else { return }
            Task { await self.interrupt() }
        }
    }

    /// How long the current recording is (seconds), for the clock.
    public var elapsed: TimeInterval { state == .recording ? recorder.currentTime : 0 }

    /// Whether the speech of the language of the device can be turned into text here (shown before recording).
    public var canTranscribe: Bool { transcriber.availability(for: locale) == .available }

    /// Whether the sheet may be closed by the user right now (not while recording or storing).
    public var isBusy: Bool {
        switch state {
        case .recording, .saving: true
        default: false
        }
    }

    // MARK: Flow

    /// Opens the sheet: ready to record, or a failure when the Inbox is protected (nothing is recorded in vain).
    public func open() {
        guard state == .idle else { return }
        notice = nil
        file = nil
        transcript = nil
        state = session.captureFolderAcceptsAttachments ? .ready : .failed(.locked)
    }

    /// Closes the sheet. Not while recording or storing; a recording that could not be stored stays in the pending
    /// directory.
    public func close() {
        guard !isBusy else { return }
        release()
        state = .idle
    }

    /// Asks for the permissions and starts recording.
    public func start() async {
        guard state == .ready else { return }
        guard await recorder.requestMicrophone() else {
            state = .failed(.microphoneDenied)
            return
        }
        // Asked now, so the dialog of the system does not come while the user speaks.
        speechAllowed = canTranscribe ? await transcriber.requestAuthorization() : false
        guard state == .ready else { return }
        let url = pendingDirectory.appendingPathComponent(VoiceNote.pendingFileName(for: now(), id: makeID()))
        // The name is claimed before anything is written: a file that is taken (by another window, or by a
        // recording that was left) is never overwritten.
        guard Self.claimed.insert(url.path).inserted, !FileManager.default.fileExists(atPath: url.path) else {
            state = .failed(.recordingFailed(message: ""))
            return
        }
        do {
            try FileManager.default.createDirectory(at: pendingDirectory, withIntermediateDirectories: true)
            try recorder.start(at: url)
        } catch {
            Self.claimed.remove(url.path)
            state = .failed(.recordingFailed(message: error.localizedDescription))
            return
        }
        file = url
        generation += 1
        notice = nil
        state = .recording
    }

    /// Ends the recording and stores it, with a transcript when the device can make one.
    public func stop() async {
        guard state == .recording else { return }
        await finish(transcribe: true, notice: nil)
    }

    /// Throws the recording away and goes back to ready.
    public func discard() {
        guard state == .recording else { return }
        recorder.cancel()
        removeFile()
        state = .ready
    }

    /// The recording was interrupted (a call, the app left the screen, the notes were locked): the file is finished
    /// as it is and stored as a recording without a transcript. The simplest safe way: the work of the recognizer is
    /// not continued in the background, and nothing recorded is lost.
    ///
    /// Also while the speech is being turned into text: the recognition is cancelled and the recording is stored
    /// at once without a transcript; the flow that waited for the recognizer sees it was overtaken and stores
    /// nothing, so the recording is stored once.
    public func interrupt() async {
        switch state {
        case .recording:
            await finish(transcribe: false, notice: .interrupted)
        case .saving(transcribing: true):
            generation += 1
            recognition?.cancel()
            recognition = nil
            transcript = nil
            await store(notice: .interrupted)
        default:
            return
        }
    }

    /// Stores the kept recording again after a failure.
    public func retry() async {
        guard case .failed(let issue) = state, file != nil, issue != .microphoneDenied else { return }
        await store(notice: notice)
    }

    public func dismissSaved() { saved = nil }

    // MARK: Leftovers

    /// Stores the recordings an earlier run left in the pending directory (the app was ended while recording, or
    /// a recording could not be stored) as recordings without a transcript. Returns how many were stored.
    @discardableResult
    public func recoverLeftovers() async -> Int {
        guard state == .idle else { return 0 }
        let directory = pendingDirectory
        let names = await OffMain.job {
            ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []).sorted()
        }.value
        var stored = 0
        for name in names where VoiceNote.isPending(fileName: name) {
            let url = directory.appendingPathComponent(name)
            guard Self.claimed.insert(url.path).inserted else { continue }
            defer { Self.claimed.remove(url.path) }
            guard await storeLeftover(url) else { continue }
            stored += 1
        }
        if stored > 0 {
            notice = .recovered
            saved = savedName
        }
        return stored
    }

    private func storeLeftover(_ url: URL) async -> Bool {
        guard let data = try? await OffMain.job({ try Data(contentsOf: url) }).value else { return false }
        if data.isEmpty {
            try? FileManager.default.removeItem(at: url)
            return false
        }
        do {
            try await session.captureVoiceNote(data, transcript: nil, title: fallbackTitle)
            try? FileManager.default.removeItem(at: url)
            return true
        } catch {
            return false
        }
    }

    // MARK: -

    private var savedName: String { VaultSession.displayName(ofCaptureFolder: session.captureFolder) }

    private func finish(transcribe: Bool, notice: VoiceNoteNotice?) async {
        guard let url = file else { return }
        let usable = recorder.stop()
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? nil
        guard usable, (size ?? 0) > 0 else {
            removeFile()
            state = .failed(.recordingFailed(message: ""))
            return
        }
        state = .saving(transcribing: false)
        var notice = notice
        if transcribe {
            let mine = generation
            notice = await makeTranscript(of: url, generation: mine)
            // An interruption stored the recording while the recognizer was still working.
            guard mine == generation else { return }
        }
        await store(notice: notice)
    }

    /// Fills ``transcript``; the notice says why there is none.
    private func makeTranscript(of url: URL, generation mine: Int) async -> VoiceNoteNotice? {
        guard canTranscribe else { return .languageUnavailable(language: locale.identifier) }
        guard speechAllowed else { return .speechDenied }
        state = .saving(transcribing: true)
        do {
            let job = Task { [transcriber, locale] in try await transcriber.transcribe(url, locale: locale) }
            recognition = job
            let text = try await job.value
            // Overtaken by an interruption: nothing of this recognition is kept.
            guard mine == generation else { return nil }
            recognition = nil
            let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty else { return .nothingRecognized }
            transcript = clean
            return nil
        } catch {
            return .transcriptionFailed
        }
    }

    private func store(notice: VoiceNoteNotice?) async {
        guard let url = file else { return }
        state = .saving(transcribing: false)
        self.notice = notice
        guard let data = try? await OffMain.job({ try Data(contentsOf: url) }).value else {
            state = .failed(.storeFailed(message: ""))
            return
        }
        do {
            let title = VoiceNote.title(transcript: transcript, fallback: fallbackTitle)
            try await session.captureVoiceNote(data, transcript: transcript, title: title)
            removeFile()
            saved = savedName
            state = .done(folder: savedName)
        } catch QuickCaptureError.locked {
            state = .failed(.locked)
        } catch QuickCaptureError.empty {
            removeFile()
            state = .failed(.empty)
        } catch {
            let message = (error as? QuickCaptureError).map { if case .failed(let text) = $0 { text } else { "" } }
            state = .failed(.storeFailed(message: message ?? error.localizedDescription))
        }
    }

    private func removeFile() {
        if let url = file { try? FileManager.default.removeItem(at: url) }
        release()
    }

    /// Lets go of the file (it is kept on the disk when it was not removed first).
    private func release() {
        if let url = file { Self.claimed.remove(url.path) }
        file = nil
        transcript = nil
    }
}
