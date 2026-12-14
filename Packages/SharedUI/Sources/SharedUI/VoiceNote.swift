import Foundation

/// Why a voice note (docs/09, "Rychlé zachycení") was not stored. The app shows its own localized text.
public enum VoiceNoteIssue: Error, Equatable, Sendable {
    /// The microphone is not allowed; the user can allow it in the Settings of the system.
    case microphoneDenied
    /// The recorder could not start or the recording is unusable; `message` is the description of the system.
    case recordingFailed(message: String)
    /// The Inbox folder is protected: a recording is never written next to its encrypted notes.
    case locked
    /// The recording is empty (nothing was recorded).
    case empty
    /// The vault could not store the recording; the recording is kept and can be saved again.
    case storeFailed(message: String)
}

/// Why a voice note was stored as a recording only (without a transcript). Not a failure: nothing is lost.
public enum VoiceNoteNotice: Equatable, Sendable {
    /// Speech recognition is not allowed.
    case speechDenied
    /// Transcription on the device is not available for the language of the device.
    case languageUnavailable(language: String)
    /// The recognizer failed.
    case transcriptionFailed
    /// The recognizer found no words.
    case nothingRecognized
    /// The recording was interrupted (a call, the app left the screen) and finished without a transcript.
    case interrupted
    /// A recording left behind by an earlier run of the app was stored.
    case recovered
}

/// Whether speech can be turned into text on the device, for a language.
public enum TranscriptionAvailability: Equatable, Sendable {
    case available
    /// The language is not supported at all, or it is supported only with the help of a server (never used).
    case unavailable
}

/// Records one voice note into a file (AVFoundation in the app, a fake in tests).
@MainActor
public protocol VoiceRecording: AnyObject {
    /// Asks for the permission to use the microphone (at the first use the system asks the user).
    func requestMicrophone() async -> Bool
    /// Starts recording an AAC (`m4a`) file at `url`.
    func start(at url: URL) throws
    /// Ends the recording and finishes the file. `false` when the file is not usable.
    func stop() -> Bool
    /// Ends the recording; the file is no longer wanted (the caller deletes it).
    func cancel()
    /// How long the current recording is (seconds).
    var currentTime: TimeInterval { get }
    /// Called when the system takes the microphone (a call, an alarm) or ends the recording on its own.
    var onInterruption: (@MainActor () -> Void)? { get set }
}

/// Turns the speech of a file into text, only on the device (Speech in the app, a fake in tests).
public protocol VoiceTranscribing: Sendable {
    /// Asks for the permission to recognize speech.
    func requestAuthorization() async -> Bool
    /// Whether the speech of `locale` can be recognized on the device.
    func availability(for locale: Locale) -> TranscriptionAvailability
    /// The text of the speech in `file`. Must never send the audio away from the device.
    func transcribe(_ file: URL, locale: Locale) async throws -> String
}

/// The rules of a voice note: how it is named and what the text of its note is. Pure, so tested without a microphone.
public enum VoiceNote {
    /// The extension of the recording (AAC in an MPEG-4 container).
    public static let fileExtension = "m4a"

    /// The name of the file a recording is written to while it is made: `date` (UTC, so the same on every device)
    /// and `id`, which makes it unique when two windows start in the same second.
    public static func pendingFileName(for date: Date, id: String) -> String {
        let parts = Calendar(identifier: .gregorian).utcComponents(of: date)
        let stamp = String(
            format: "%04d%02d%02d-%02d%02d%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0,
            parts.hour ?? 0, parts.minute ?? 0, parts.second ?? 0)
        return pendingPrefix + stamp + "-" + id + "." + fileExtension
    }

    /// The prefix of a recording in progress; the files with it are what an interrupted run leaves behind.
    public static let pendingPrefix = "Recording-"

    /// Whether `name` is the name of a recording in progress.
    public static func isPending(fileName name: String) -> Bool {
        name.hasPrefix(pendingPrefix) && name.hasSuffix("." + fileExtension)
    }

    /// The title of the note: the first line of the transcript, `fallback` (the localized "Voice note") without one.
    public static func title(transcript: String?, fallback: String) -> String {
        guard let transcript else { return fallback }
        return QuickCapture.title(from: transcript, fallback: fallback)
    }

    /// The text of the note: the links of the recording, and under them the transcript when there is one.
    public static func noteText(links: [String], transcript: String?) -> String {
        let head = links.joined(separator: "\n") + "\n"
        guard let text = transcript?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            return head
        }
        return head + "\n" + text + "\n"
    }

    /// The language of the transcript: the first language of the device that is set, else `fallback`.
    public static func locale(preferredLanguages: [String], fallback: Locale = .current) -> Locale {
        guard let first = preferredLanguages.first(where: { !$0.isEmpty }) else { return fallback }
        return Locale(identifier: first)
    }

    /// `m:ss` of a time in seconds (the clock of the recording).
    public static func clock(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

extension Calendar {
    fileprivate func utcComponents(of date: Date) -> DateComponents {
        var calendar = self
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
    }
}

extension VaultSession {
    /// Whether the capture folder takes an attachment: a protected one does not (docs/09).
    public var captureFolderAcceptsAttachments: Bool {
        refreshLockedFolders()
        return !isInLockedFolder(captureFolder)
    }

    /// Stores a recording (`m4a` data) as an attachment of a new note in the Inbox folder; the note holds its link
    /// and under it the `transcript`, when there is one.
    @discardableResult
    public func captureVoiceNote(_ audio: Data, transcript: String?, title: String) async throws -> CapturedNote {
        guard !audio.isEmpty else { throw QuickCaptureError.empty }
        return try await captureAttachments([(audio, VoiceNote.fileExtension)], title: title, extraText: transcript)
    }
}
