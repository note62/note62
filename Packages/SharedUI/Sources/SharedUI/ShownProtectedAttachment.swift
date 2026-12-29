import Foundation
import Observation

/// The protected attachment a view shows from memory (docs/16). It follows its own path, so that nothing old stays on
/// the screen: a replaced file (a synchronization or another app) moves `generation` for the view to load it again,
/// and a file that is gone (deleted, moved, protection removed) drops the content at once.
@MainActor
@Observable
public final class ShownProtectedAttachment {
    public let path: String
    /// The decrypted content; `nil` while it is read, after the file is gone and after `stop()`.
    public private(set) var content: ProtectedAttachmentContent?
    public private(set) var isGone = false
    /// Counts the replacements of the file.
    public private(set) var generation = 0
    @ObservationIgnored let session: VaultSession
    @ObservationIgnored private var observer: UUID?
    @ObservationIgnored private var showing: UUID?

    public init(session: VaultSession, path: String) {
        self.session = session
        self.path = path
    }

    /// Reads the content again; the caller does it at the start and whenever `generation` or the lock state changes.
    public func load() async {
        observe()
        content = nil
        check(changed: false)
        guard !isGone else { return }
        let loaded = await session.protectedAttachmentContent(at: path)
        guard !Task.isCancelled, !isGone, observer != nil else { return }
        content = loaded
    }

    /// The view went away: the content is dropped and nothing is followed any more.
    public func stop() {
        if let observer { session.observers.files[observer] = nil }
        observer = nil
        content = nil
        if let showing { session.endShowingFile(showing) }
        showing = nil
    }

    private func observe() {
        guard observer == nil else { return }
        let id = UUID()
        observer = id
        showing = session.beginShowingFile(path)
        session.observers.files[id] = { [weak self] changes in
            guard let self else { return }
            self.check(changed: changes(self.path))
        }
    }

    private func check(changed: Bool) {
        let gone = session.root.item(at: path) == nil && !VaultSession.isFileOnDisk(session.vault, path)
        if gone {
            content = nil
        } else if changed || isGone {
            generation &+= 1
        }
        if gone != isGone { isGone = gone }
    }
}
