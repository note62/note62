import SharedUI
import SwiftUI
import ThemeKit
import VaultKit

/// The window of a new task under the icon (the shortcut of a new task).
struct CaptureDeskView: View {
    let model: CaptureDeskModel
    var close: () -> Void
    var openTaskNote: (String, VaultSession) -> Void = { _, _ in }
    @Environment(AppearanceModel.self) private var appearance
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    private var chrome: ChromePalette { ChromePalette(appearance.active(colorScheme, contrast)) }

    var body: some View {
        QuickTaskView(model: model, chrome: chrome, close: close, openNote: openTaskNote)
            .frame(width: CaptureDesk.size(for: .task).width, height: CaptureDesk.size(for: .task).height)
            .background(chrome.background)
            .environment(\.chrome, chrome)
            .preferredColorScheme(appearance.preferredColorScheme)
            .tint(chrome.accent)
            .onExitCommand(perform: close)
    }
}
