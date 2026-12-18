import Foundation
import Observation
import VaultKit

/// The state of the sharing window and what Save does: the record goes into the mailbox of the shared container and the
/// extension ends; the app writes the note (docs/10, "Sdílení do Note62").
@MainActor @Observable
final class ShareModel {
    enum Phase: Equatable {
        case loading
        case ready
        /// Nothing with a web address was shared.
        case noAddress
    }

    var phase = Phase.loading
    /// Why the last Save failed; the window stays open so the user can try again.
    var failure: String?
    var draft = ShareClipDraft(url: "")
    private let mailbox: ShareClipMailbox?
    private let finish: (Bool) -> Void

    /// - Parameters:
    ///   - mailbox: the mailbox of the app group, `nil` when the build has none (an unsigned build).
    ///   - finish: ends the extension (`true` = the clip was saved, `false` = cancelled).
    init(mailbox: ShareClipMailbox? = ShareClipMailbox.shared(), finish: @escaping (Bool) -> Void) {
        self.mailbox = mailbox
        self.finish = finish
    }

    var canSave: Bool { phase == .ready && mailbox != nil }

    /// The window is useless without a mailbox: say so instead of losing the link silently.
    var hasMailbox: Bool { mailbox != nil }

    func apply(_ content: SharedContent) {
        guard let url = content.url else {
            phase = .noAddress
            return
        }
        draft = ShareClipDraft(
            url: url.absoluteString, title: content.title.isEmpty ? (url.host ?? "") : content.title,
            selection: content.selection)
        phase = .ready
    }

    func save(now: Date = Date()) {
        guard canSave, let mailbox else { return }
        do {
            try mailbox.submit(draft.clip(captured: now))
            finish(true)
        } catch {
            failure = error.localizedDescription
        }
    }

    func cancel() { finish(false) }
}
