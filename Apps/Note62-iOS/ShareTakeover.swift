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
    private static let destination = ShareDestination()

    /// Offers `session` as the destination, leaves its folders for the window of the extension and takes the records.
    /// `isActive`: its window is in front; otherwise the vault of the active window stays the destination. A session
    /// still scanning its vault is left alone; the window calls again when the scan is done.
    static func run(_ session: VaultSession?, isActive: Bool) async {
        guard let session, !session.isStopped, !session.isLoading, let mailbox = ShareClipMailbox.shared() else {
            return
        }
        writePlaces(session, isActive: isActive)
        if let intake {
            await intake.drain()
        } else {
            let intake = ShareClipIntake(
                mailbox: mailbox, writer: { ShareTakeover.destination.session },
                photo: { url in
                    // A photo of the library is stored like one inserted into a note (docs/05).
                    guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
                    return await ImageAttachment.source(data, type: UTType(filenameExtension: url.pathExtension))
                },
                pictures: {
                    // The background refresh has about 30 seconds, also for the synchronization.
                    let inBackground = UIApplication.shared.applicationState == .background
                    return ArticlePictures(limits: .init(time: .seconds(inBackground ? 8 : 30)))
                })
            Self.intake = intake
            intake.start()
            await intake.drain()
        }
    }

    /// Leaves the folders of `session` for the window of the extension, when it is the destination.
    static func writePlaces(_ session: VaultSession?, isActive: Bool) {
        guard let session, !session.isLoading, destination.offer(session, isActive: isActive),
            case .success(let container) = SharedContainer.url()
        else { return }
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
            .task(id: LoadedSession(model.session)) {
                await ShareTakeover.run(model.session, isActive: scenePhase == .active)
            }
            .onChange(of: scenePhase) {
                if scenePhase == .active {
                    Task { await ShareTakeover.run(model.session, isActive: true) }
                } else {
                    // The folders and their locks as they are when the app is left.
                    ShareTakeover.writePlaces(model.session, isActive: false)
                }
            }
            // A shared file may have waited for a folder that is not protected any more.
            .onChange(of: model.session?.lockedFolders) {
                Task { await ShareTakeover.run(model.session, isActive: scenePhase == .active) }
            }
            .onChange(of: model.session?.isProtectionUnclear) {
                ShareTakeover.writePlaces(model.session, isActive: scenePhase == .active)
            }
    }
}

/// The vault of a window and whether it has been scanned.
struct LoadedSession: Hashable {
    let session: ObjectIdentifier?
    let isLoading: Bool

    @MainActor init(_ session: VaultSession?) {
        self.session = session.map(ObjectIdentifier.init)
        isLoading = session?.isLoading ?? true
    }
}
