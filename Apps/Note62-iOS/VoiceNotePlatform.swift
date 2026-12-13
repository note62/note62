import AVFoundation
import Foundation
import SharedUI
import Speech

/// Records a voice note with `AVAudioRecorder` as AAC in an `m4a` file (the thin platform part of the voice note;
/// the flow is `VoiceNoteModel`). The audio session is active only while recording.
@MainActor
final class AVVoiceRecorder: NSObject, VoiceRecording, @preconcurrency AVAudioRecorderDelegate {
    var onInterruption: (@MainActor () -> Void)?
    private var recorder: AVAudioRecorder?
    private var observer: (any NSObjectProtocol)?

    var currentTime: TimeInterval { recorder?.currentTime ?? 0 }

    func requestMicrophone() async -> Bool {
        await AVAudioApplication.requestRecordPermission()
    }

    func start(at url: URL) throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record, mode: .default)
        try session.setActive(true)
        // Everything that fails from here on gives the audio session back, as `finish()` does.
        do { try begin(at: url, session: session) } catch {
            finish()
            throw error
        }
    }

    private func begin(at url: URL, session: AVAudioSession) throws {
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 44_100,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 64_000,
            AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
        ]
        let recorder = try AVAudioRecorder(url: url, settings: settings)
        recorder.delegate = self
        guard recorder.record() else { throw CocoaError(.fileWriteUnknown) }
        self.recorder = recorder
        observer = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification, object: session, queue: .main
        ) { [weak self] note in
            let began = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            guard began == AVAudioSession.InterruptionType.began.rawValue else { return }
            MainActor.assumeIsolated { self?.onInterruption?() }
        }
    }

    func stop() -> Bool {
        defer { finish() }
        guard let recorder else { return false }
        recorder.stop()
        return true
    }

    func cancel() {
        recorder?.stop()
        finish()
    }

    private func finish() {
        recorder = nil
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    func audioRecorderEncodeErrorDidOccur(_ recorder: AVAudioRecorder, error: (any Error)?) {
        onInterruption?()
    }
}

/// Turns the speech of a recording into text with `SFSpeechRecognizer`, only on the device: a request that is not
/// handled on the device is never made, so the audio does not leave it.
struct DeviceSpeechTranscriber: VoiceTranscribing {
    struct Unavailable: Error {}
    /// The longest a recognition may take; a recognizer that does not answer must not keep the sheet waiting.
    private static let timeout: TimeInterval = 300

    func requestAuthorization() async -> Bool {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0 == .authorized) }
        }
    }

    func availability(for locale: Locale) -> TranscriptionAvailability {
        guard let recognizer = SFSpeechRecognizer(locale: locale), recognizer.supportsOnDeviceRecognition else {
            return .unavailable
        }
        return .available
    }

    func transcribe(_ file: URL, locale: Locale) async throws -> String {
        guard let recognizer = SFSpeechRecognizer(locale: locale), recognizer.supportsOnDeviceRecognition else {
            throw Unavailable()
        }
        let request = SFSpeechURLRecognitionRequest(url: file)
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = false
        let job = Recognition()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                job.begin(continuation)
                job.task = recognizer.recognitionTask(with: request) { result, error in
                    if let result, result.isFinal {
                        job.finish(.success(result.bestTranscription.formattedString))
                    } else if let error {
                        job.finish(.failure(error))
                    }
                }
                DispatchQueue.global().asyncAfter(deadline: .now() + Self.timeout) {
                    job.finish(.failure(Unavailable()))
                }
            }
        } onCancel: {
            job.finish(.failure(CancellationError()))
        }
    }

    /// One recognition: the continuation is resumed once, whatever answers first (the result, an error, the timeout).
    private final class Recognition: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<String, any Error>?
        var task: SFSpeechRecognitionTask?

        func begin(_ continuation: CheckedContinuation<String, any Error>) {
            lock.withLock { self.continuation = continuation }
        }

        func finish(_ result: Result<String, any Error>) {
            let waiting = lock.withLock {
                defer { continuation = nil }
                return continuation
            }
            guard let waiting else { return }
            task?.cancel()
            waiting.resume(with: result)
        }
    }
}
