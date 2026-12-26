import SharedUI
import SwiftUI
import UniformTypeIdentifiers
import VaultKit

/// Takes what the Share extension left in the mailbox into the vault used last (docs/10): at the start, when a window
/// becomes active, when the mailbox changes and in the background refresh. One intake for all the windows, so a record
/// is never written by two of them.
@MainActor
enum ShareTakeover {
    private static var intake: ShareClipIntake?
    /// The vault of the window that was active last.
    private static weak var session: VaultSession?

    /// Takes the records into `session` and leaves its folders for the window of the extension. A session still
    /// scanning its vault is left alone; the window calls again when the scan is done.
    static func run(_ session: VaultSession?) async {
        guard let session, !session.isStopped, !session.isLoading, let mailbox = ShareClipMailbox.shared() else {
            return
        }
        self.session = session
        writePlaces(session)
        if let intake {
            await intake.drain()
        } else {
            let intake = ShareClipIntake(
                mailbox: mailbox, writer: { ShareTakeover.session.flatMap { $0.isStopped ? nil : $0 } },
                photo: { url in
                    // A photo of the library is stored like one inserted into a note (docs/05).
                    guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
                    return await ImageAttachment.source(data, type: UTType(filenameExtension: url.pathExtension))
                })
            Self.intake = intake
            intake.start()
            await intake.drain()
        }
    }

    static func writePlaces(_ session: VaultSession?) {
        guard let session, !session.isStopped, case .success(let container) = SharedContainer.url() else { return }
        session.writeSharePlaces(to: container)
    }
}

/// The takeover of a window: see ``ShareTakeover``.
struct ShareTakeoverModifier: ViewModifier {
    let model: AppModel
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content
            // Again when the first scan of the vault is done: until then nothing is taken (the folders are not known).
            .task(id: LoadedSession(model.session)) { await ShareTakeover.run(model.session) }
            .onChange(of: scenePhase) {
                if scenePhase == .active {
                    Task { await ShareTakeover.run(model.session) }
                } else {
                    // The folders and their locks as they are when the app is left.
                    ShareTakeover.writePlaces(model.session)
                }
            }
            .onChange(of: model.session?.lockedFolders) { ShareTakeover.writePlaces(model.session) }
    }
}

/// The vault of a window and whether it has been scanned.
private struct LoadedSession: Hashable {
    let session: ObjectIdentifier?
    let isLoading: Bool

    @MainActor init(_ session: VaultSession?) {
        self.session = session.map(ObjectIdentifier.init)
        isLoading = session?.isLoading ?? true
    }
}
