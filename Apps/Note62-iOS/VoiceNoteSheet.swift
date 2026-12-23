import SharedUI
import SwiftUI
import UIKit

/// The sheet of the voice note (docs/09): ready, recording (the clock, stop, discard), storing, done or failed.
/// Everything it shows is `VoiceNoteModel`; this only draws it.
struct VoiceNoteSheet: View {
    let model: VoiceNoteModel
    @Environment(\.themePalette) private var palette
    @ScaledMetric(relativeTo: .largeTitle) private var clockSize: CGFloat = 44

    var body: some View {
        ScrollsAtLargeText { sheet }
            .background(palette.background)
            .mediumDetentForTextSize()
            // A swipe must not end a recording or a write; the buttons do that on purpose.
            .interactiveDismissDisabled(model.isBusy)
    }

    private var sheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Voice Note")
                .font(.headline)
                .foregroundStyle(palette.text)
                .accessibilityAddTraits(.isHeader)
            content
            Spacer(minLength: 0)
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    @ViewBuilder private var content: some View {
        switch model.state {
        case .idle: EmptyView()
        case .ready: ready
        case .recording: recording
        case .saving(let transcribing): saving(transcribing: transcribing)
        case .done(let folder): done(folder: folder)
        case .failed(let issue): failed(issue)
        }
    }

    private var ready: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(
                model.canTranscribe
                    ? "The speech is turned into text on this device."
                    : "The speech cannot be turned into text on this device, so only the recording is saved."
            )
            .font(.callout)
            .foregroundStyle(palette.muted)
            HStack(spacing: 8) {
                ActionButton(title: "Cancel") { model.close() }
                Spacer()
                ActionButton(title: "Record", kind: .primary) { Task { await model.start() } }
            }
        }
    }

    private var recording: some View {
        VStack(alignment: .leading, spacing: 12) {
            TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                Text(VoiceNote.clock(model.elapsed))
                    .font(.system(size: clockSize, weight: .light).monospacedDigit())
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .foregroundStyle(palette.text)
                    .accessibilityLabel(Text("Recording"))
                    .accessibilityValue(Text(VoiceNote.clock(model.elapsed)))
            }
            HStack(spacing: 8) {
                ActionButton(title: "Discard") { model.discard() }
                Spacer()
                ActionButton(title: "Stop", kind: .primary) { Task { await model.stop() } }
            }
        }
    }

    private func saving(transcribing: Bool) -> some View {
        HStack(spacing: 10) {
            ProgressView()
            Text(transcribing ? "Transcribing on this device…" : "Saving…")
                .foregroundStyle(palette.muted)
        }
    }

    private func done(folder: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Saved to \(folder)")
                .foregroundStyle(palette.text)
            if let notice = model.notice {
                Text(VoiceNoteText.message(for: notice))
                    .font(.callout)
                    .foregroundStyle(palette.muted)
            }
            HStack {
                Spacer()
                ActionButton(title: "Done", kind: .primary) { model.close() }
            }
        }
    }

    private func failed(_ issue: VoiceNoteIssue) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(VoiceNoteText.message(for: issue))
                .font(.callout)
                .foregroundStyle(palette.dangerText)
            HStack(spacing: 8) {
                ActionButton(title: "Close") { model.close() }
                Spacer()
                if issue == .microphoneDenied {
                    ActionButton(title: "Open Settings", kind: .primary, action: openSettings)
                } else if case .storeFailed = issue {
                    ActionButton(title: "Try Again", kind: .primary) { Task { await model.retry() } }
                }
            }
        }
    }

    private func openSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
    }
}

/// The texts of the voice note (localized).
enum VoiceNoteText {
    static func message(for issue: VoiceNoteIssue) -> String {
        switch issue {
        case .microphoneDenied:
            String(localized: "Note62 may not use the microphone. Allow it in Settings > Note62 > Microphone.")
        case .locked: String(localized: "The Inbox folder is protected, so nothing is written to it from here.")
        case .empty: String(localized: "Nothing was recorded.")
        case .recordingFailed(let message) where !message.isEmpty: message
        case .recordingFailed: String(localized: "The recording could not be made.")
        case .storeFailed(let message) where !message.isEmpty:
            String(localized: "The recording could not be saved: \(message) It is kept, so you can try again.")
        case .storeFailed: String(localized: "The recording could not be saved. It is kept, so you can try again.")
        }
    }

    static func message(for notice: VoiceNoteNotice) -> String {
        switch notice {
        case .speechDenied:
            String(
                localized:
                    "Only the recording is saved: speech recognition is not allowed. Allow it in Settings > Note62 > Speech Recognition."
            )
        case .languageUnavailable:
            String(
                localized:
                    "Only the recording is saved: the speech cannot be turned into text on this device in its language."
            )
        case .transcriptionFailed:
            String(localized: "Only the recording is saved: the speech could not be turned into text.")
        case .nothingRecognized:
            String(localized: "Only the recording is saved: no words were recognized.")
        case .interrupted:
            String(localized: "The recording was interrupted and is saved without a transcript.")
        case .recovered:
            String(localized: "A recording that was left unsaved was saved without a transcript.")
        }
    }
}
