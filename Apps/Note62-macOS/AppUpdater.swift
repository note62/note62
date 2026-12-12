import Foundation
import Observation
import SharedUI
import SwiftUI

#if NOTE62_DIRECT
import Combine
import Sparkle
#endif

/// Update checks of the direct version (Sparkle 2, docs/11). The Mac App Store build compiles none of Sparkle: the
/// import and every use of it sit behind `NOTE62_DIRECT`, and only `Note62-macOS-Direct` links the package.
@MainActor @Observable
final class AppUpdater {
    /// Whether the app menu offers "Check for Updates…" at all (direct version only).
    let isOffered = BuildFlavor.isDirect
    /// Whether a check can start now: the updater is running and not in the middle of another check.
    private(set) var canCheckForUpdates = false

    #if NOTE62_DIRECT
    private let controller: SPUStandardUpdaterController?
    private var subscription: AnyCancellable?
    #endif

    init() {
        #if NOTE62_DIRECT
        let key = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String
        let feed = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String
        let enabled =
            UpdaterPolicy.isEnabled(isDirectBuild: true, publicEDKey: key) && UpdaterPolicy.isValidFeedURL(feed)
        // Without the public key Sparkle could not verify an update, so the updater is not even created.
        guard enabled else {
            controller = nil
            return
        }
        let controller = SPUStandardUpdaterController(
            startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
        self.controller = controller
        subscription = controller.updater.publisher(for: \.canCheckForUpdates)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] value in self?.canCheckForUpdates = value }
        #endif
    }

    func checkForUpdates() {
        #if NOTE62_DIRECT
        controller?.checkForUpdates(nil)
        #endif
    }
}

/// The "Check for Updates…" item right below "About Note62" in the app menu.
struct UpdateCommands: Commands {
    let updater: AppUpdater

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            if updater.isOffered {
                Button("Check for Updates…") { updater.checkForUpdates() }
                    .disabled(!updater.canCheckForUpdates)
            }
        }
    }
}
