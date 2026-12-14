import AppKit
import SharedUI
import SwiftUI

/// Receives the URLs the system hands to the app (docs/10): `note62://open?vault=…&path=…` from Calendar, Reminders
/// or another app. Only that host is acted on; everything else is ignored.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NoteLinkOpener.shared.didHandle = { NSApp.activate(ignoringOtherApps: true) }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        NoteLinkOpener.shared.handle(urls)
    }
}

/// Reports the window to the opener of note links and shows the message of a link that opened nothing.
private struct NoteLinkModifier: ViewModifier {
    let model: AppModel
    @Environment(\.controlActiveState) private var controlActiveState

    func body(content: Content) -> some View {
        content
            .onChange(of: controlActiveState, initial: true) {
                if controlActiveState == .key { NoteLinkOpener.shared.markActive(model) }
            }
            .onDisappear { NoteLinkOpener.shared.unregister(model) }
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
    /// The window takes links `note62://open?…` (after it has restored its vault, see `RootView.start()`).
    func noteLinks(for model: AppModel) -> some View {
        modifier(NoteLinkModifier(model: model))
    }
}
