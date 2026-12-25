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
        /// Nothing that can be kept was shared.
        case nothing
    }

    var phase = Phase.loading
    /// Why the last Save failed; the window stays open so the user can try again.
    var failure: String?
    var draft = ShareClipDraft()
    /// Where the note goes, as chosen in the window of the iPhone and the iPad.
    var place = ShareClipPlace.webClips
    /// The folders the app offers besides the Inbox and WebClips.
    private(set) var folders: [String] = []
    private let acceptsText: Bool
    private let places: SharePlaces?
    private let mailbox: ShareClipMailbox?
    private let finish: (Bool) -> Void

    /// - Parameters:
    ///   - mailbox: the mailbox of the app group, `nil` when the build has none (an unsigned build).
    ///   - finish: ends the extension (`true` = the clip was saved, `false` = cancelled).
    ///   - places: the folders the app left in the shared container.
    ///   - acceptsText: a text without an address is kept too (the iPhone and the iPad).
    init(
        mailbox: ShareClipMailbox? = ShareClipMailbox.shared(),
        places: SharePlaces? = (try? SharedContainer.url().get()).flatMap(SharePlaces.load(from:)),
        acceptsText: Bool = false, finish: @escaping (Bool) -> Void
    ) {
        self.mailbox = mailbox
        self.places = places
        self.acceptsText = acceptsText
        folders = places?.folders ?? []
        self.finish = finish
    }

    var canSave: Bool { phase == .ready && mailbox != nil }

    /// The window is useless without a mailbox: say so instead of losing the link silently.
    var hasMailbox: Bool { mailbox != nil }

    func apply(_ content: SharedContent) {
        if let url = content.url {
            draft = ShareClipDraft(
                url: url.absoluteString, title: content.title.isEmpty ? (url.host ?? "") : content.title,
                selection: content.selection)
            place = .webClips
        } else if acceptsText, let text = content.text {
            draft = ShareClipDraft(title: WebClipNote.fileName(title: content.title, text: text), text: text)
            place = .inbox
        } else {
            phase = .nothing
            return
        }
        phase = .ready
    }

    func save(now: Date = Date()) {
        guard canSave, let mailbox else { return }
        // The Mac has no choice of the place: its records leave it to the app.
        if acceptsText {
            draft.place = place
            draft.vault = places?.vault
        }
        do {
            try mailbox.submit(draft.clip(captured: now))
            finish(true)
        } catch {
            failure = error.localizedDescription
        }
    }

    func cancel() { finish(false) }
}
