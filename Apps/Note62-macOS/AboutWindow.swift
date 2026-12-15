import AppKit
import SharedUI
import SwiftUI
import ThemeKit

/// The "About Note62" window (docs/09): logo, name, slogan, version, copyright, links and, in the direct version,
/// the update check. A single fixed-size window in the look of the app (solid background, `AppButtonStyle`).
struct AboutWindowView: View {
    let updater: AppUpdater
    @Environment(AppearanceModel.self) private var appearance
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.openWindow) private var openWindow
    @State private var copied = false

    private let info = AboutInfo(infoDictionary: Bundle.main.infoDictionary)
    private var chrome: ChromePalette { ChromePalette(appearance.active(colorScheme, contrast)) }

    var body: some View {
        VStack(spacing: 14) {
            Image("Logo")
                .resizable()
                .scaledToFit()
                .frame(height: 84)
                .accessibilityHidden(true)
            VStack(spacing: 4) {
                Text(verbatim: "Note62").font(chrome.font(22, .semibold)).foregroundStyle(chrome.text)
                Text("A diamond among note-taking apps").font(chrome.font(12, .regular)).foregroundStyle(chrome.muted)
            }
            Text(info.versionLine)
                .font(chrome.font(12, .medium))
                .foregroundStyle(chrome.text)
                .textSelection(.enabled)
            Text(info.copyright).font(chrome.font(11, .regular)).foregroundStyle(chrome.muted)
            // Two rows: with the update check of the direct build, four localized labels do not fit the width of the
            // window in one row (the labels are one line and the window cannot be widened).
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    Button("Website") { NSWorkspace.shared.open(AboutInfo.websiteURL) }
                    Button("Source Code") { NSWorkspace.shared.open(AboutInfo.repositoryURL) }
                    Button(copied ? "Copied" : "Copy Version") { copyVersion() }
                }
                Button("Licenses") { openWindow(id: WindowID.licenses) }
                if updater.isOffered {
                    Button("Check for Updates…") { updater.checkForUpdates() }
                        .disabled(!updater.canCheckForUpdates)
                }
            }
            .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 24)
        .frame(width: 400)
        .fixedSize()
        .background(chrome.background)
        .environment(\.chrome, chrome)
        .preferredColorScheme(appearance.preferredColorScheme)
        .tint(appearance.active(colorScheme, contrast).tint)
    }

    private func copyVersion() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(info.reportText, forType: .string)
        copied = true
        Task {
            try? await Task.sleep(for: .seconds(2))
            copied = false
        }
    }
}

/// Replaces the system "About Note62" panel with the window above (one window: a second call only shows it).
struct AboutCommands: Commands {
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button("About Note62") { openWindow(id: WindowID.about) }
        }
    }
}
