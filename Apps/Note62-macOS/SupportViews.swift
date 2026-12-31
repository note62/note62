import AppKit
import SharedUI
import SwiftUI

/// The voluntary support of the development in the app (docs/23): the logic and the views are in `SharedUI`.
@MainActor
enum SupportSetup {
    /// The preferences stay on this Mac: the app has no iCloud entitlement for a synchronized store.
    static func makeModel() -> SupportModel {
        SupportModel(
            local: UserDefaults.standard, open: { NSWorkspace.shared.open($0) },
            // After the popover with the button has closed.
            offerLink: { url in Task { @MainActor in offerToCopy(url) } })
    }

    private static func offerToCopy(_ url: URL) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: "The page could not be opened")
        alert.informativeText = String(localized: "Copy the link and open it in your browser.")
        alert.addButton(withTitle: String(localized: "Copy Link"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.absoluteString, forType: .string)
    }
}

/// The "Support Development" item of the app menu, always there.
struct SupportCommands: Commands {
    let model: SupportModel

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            Button("Support Development") { model.support() }
        }
    }
}

/// Settings › Support.
struct SupportSettingsView: View {
    @Environment(SupportModel.self) private var model
    @Environment(\.chrome) private var chrome

    var body: some View {
        SettingsForm { SupportSettingsSections(model: model, palette: chrome) }
            .safeAreaPadding(.vertical, 4)
    }
}
