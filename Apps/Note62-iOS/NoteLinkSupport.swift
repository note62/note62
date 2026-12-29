import SharedUI
import SwiftUI
import UIKit

// Links `note62://open?vault=…&note=…`, `note62://new-task` and `note62://scan` (docs/10) on the iPhone and the iPad. What they mean is in the shared
// `NoteLinkOpener`; here the windows report to it and the one that shows the note comes to the front.

/// The window scenes of the models that take links.
@MainActor
enum NoteLinkWindows {
    private static var handles: [ObjectIdentifier: WindowHandle] = [:]

    static func add(_ model: AppModel, handle: WindowHandle) {
        handles[ObjectIdentifier(model)] = handle
        NoteLinkOpener.shared.didShow = { show($0) }
    }

    /// Hands an item of the app icon menu, asked for by a link, to the window of the model, as the menu does.
    static func perform(_ action: HomeScreenAction, in model: AppModel) {
        guard let scene = handles[ObjectIdentifier(model)]?.scene else { return }
        HomeScreenInbox.shared.post(action, to: scene.session.persistentIdentifier)
        // The window of the screen may be another than the one in front (that one has no vault, say).
        bringForward(scene)
    }

    static func remove(_ model: AppModel) {
        handles[ObjectIdentifier(model)] = nil
    }

    /// Shows the note column of the window (a narrow one is a stack) and brings the window forward when the link
    /// was handed to another one.
    private static func show(_ model: AppModel) {
        if model.linkFailure == nil, let session = model.session { SceneOpenedNotes.announce(session) }
        bringForward(model)
    }

    /// Brings the window of `model` forward when it is not in front.
    static func bringForward(_ model: AppModel) {
        if let scene = handles[ObjectIdentifier(model)]?.scene { bringForward(scene) }
    }

    private static func bringForward(_ scene: UIWindowScene) {
        guard scene.activationState != .foregroundActive, UIApplication.shared.supportsMultipleScenes else { return }
        UIApplication.shared.activateSceneSession(for: UISceneSessionActivationRequest(session: scene.session)) { _ in }
    }
}

/// Makes a window take links: it registers once it has its vault and note back (`isReady`), so that a link which
/// starts the app is not overtaken by the restored state, and shows the message of a link that opened nothing.
private struct NoteLinkModifier: ViewModifier {
    let model: AppModel
    let isReady: Bool
    @Environment(\.scenePhase) private var scenePhase
    @State private var window = WindowHandle()
    private static let handledLinks = Set(["note62://open"] + HomeScreenAction.allCases.compactMap(\.link))

    func body(content: Content) -> some View {
        content
            .background(WindowSceneReader(handle: window))
            // A link goes to a window that exists; no new one is made for it.
            .handlesExternalEvents(preferring: Self.handledLinks, allowing: ["*"])
            .onOpenURL { url in
                guard !url.isFileURL else { return }
                NoteLinkOpener.shared.performAction = NoteLinkWindows.perform
                NoteLinkOpener.shared.handle([url])
            }
            .onChange(of: scenePhase, initial: true) {
                if scenePhase == .active { NoteLinkOpener.shared.markActive(model) }
            }
            .onChange(of: isReady, initial: true) {
                guard isReady else { return }
                NoteLinkWindows.add(model, handle: window)
                NoteLinkOpener.shared.register(model)
            }
            .onDisappear {
                NoteLinkOpener.shared.unregister(model)
                NoteLinkWindows.remove(model)
            }
            .alert(
                NoteLinkFailureText.title,
                isPresented: Binding(get: { model.linkFailure != nil }, set: { if !$0 { model.linkFailure = nil } }),
                presenting: model.linkFailure
            ) { _ in
                Button("OK", role: .cancel) {}
            } message: { failure in
                Text(NoteLinkFailureText.message(failure))
            }
    }
}

extension View {
    func noteLinks(for model: AppModel, isReady: Bool) -> some View {
        modifier(NoteLinkModifier(model: model, isReady: isReady))
    }
}

/// Copy Link (docs/09), as on the Mac: the link with the ID of the note goes to the pasteboard, and a note without
/// an ID gets one first. Returns why there is no link.
@MainActor
func copyNoteLink(_ path: String, in session: VaultSession) async -> String? {
    switch await session.linkForCopy(path) {
    case .success(let link):
        UIPasteboard.general.string = link.urlString
        return nil
    case .failure(let failure):
        return failure.message
    }
}
