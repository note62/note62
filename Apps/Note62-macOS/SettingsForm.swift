import SharedUI
import SwiftUI

/// The form of a Settings pane in the colors of the theme (docs/09): no system background of the grouped form (the
/// pane shows the background of the window, `chrome.background`, up to the top edge), and the cards of the sections
/// in the color of the bars (`chrome.chrome`), which differs from the background a little in both appearances.
struct SettingsForm<Content: View>: View {
    @Environment(\.chrome) private var chrome
    private let content: Content

    init(@ViewBuilder content: () -> Content) { self.content = content() }

    var body: some View {
        Form {
            Group { content }.listRowBackground(chrome.chrome)
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .background(chrome.background)
    }
}
