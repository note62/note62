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
    /// The names of the shared files (the iPhone and the iPad), already copied into the mailbox.
    private(set) var files: [String] = []
    /// Why some shared files are not taken.
    private(set) var leftOut: [ShareFileRefusal] = []
    /// The note is a web clip; `files` are then the contact cards that belong to its address.
    private(set) var isWebClip = false
    /// The beginning of the article of the page as plain text; `nil`: there is only the link.
    private(set) var articlePreview: String?
    private var staging: ShareStaging?
    /// Saved or cancelled: the window is closing and its buttons do nothing more.
    private var hasEnded = false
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

    var canSave: Bool { !hasEnded && phase == .ready && mailbox != nil && placeTakesContent }

    /// A locked folder takes a note, but no files.
    var placeTakesContent: Bool { files.isEmpty || places?.takesFiles(place) != false }

    /// The window is useless without a mailbox: say so instead of losing the link silently.
    var hasMailbox: Bool { mailbox != nil }

    /// Takes what was copied of the shared files; call it before ``apply(_:)``.
    func take(_ staging: ShareStaging, leftOut: [ShareFileRefusal], failure: String?) {
        self.leftOut = leftOut
        self.failure = failure
        hold(staging)
    }

    private func hold(_ staging: ShareStaging) {
        if staging.files.isEmpty { staging.discard() }
        self.staging = staging.files.isEmpty ? nil : staging
        files = staging.files.map { ($0.path as NSString).lastPathComponent }
    }

    func apply(_ content: SharedContent) {
        if let url = content.url, var staging {
            // A card that only repeats the address is not kept; any other stays with it.
            staging.dropCards(of: url, names: [content.title, content.selection ?? ""])
            hold(staging)
        }
        isWebClip = content.url != nil && staging?.files.allSatisfy(\.isCard) != false
        if let staging, !files.isEmpty, !isWebClip {
            // One file that is not a photo gives the note its name.
            let stem =
                files.count == 1 && !staging.files[0].photo ? (files[0] as NSString).deletingPathExtension : ""
            draft = ShareClipDraft(
                url: content.url?.absoluteString ?? "", title: content.title.isEmpty ? stem : content.title,
                text: content.text ?? content.selection)
            place = .inbox
        } else if let url = content.url {
            draft = ShareClipDraft(
                url: url.absoluteString, title: content.title.isEmpty ? (url.host ?? "") : content.title,
                selection: content.selection, article: content.article)
            articlePreview = content.article == nil ? nil : content.articlePreview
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
            try mailbox.submit(draft.clip(captured: now), staging: staging)
            hasEnded = true
            finish(true)
        } catch {
            failure = error.localizedDescription
        }
    }

    func cancel() {
        guard !hasEnded else { return }
        hasEnded = true
        staging?.discard()
        finish(false)
    }
}
