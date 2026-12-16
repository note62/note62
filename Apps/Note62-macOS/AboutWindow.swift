import AppKit
import SharedUI
import SwiftUI
import ThemeKit

/// The "About Note62" window (docs/09): logo, version, copyright, links and, in the direct version, the update check.
/// A single fixed-size window without a title bar, always in the dark look on the glow background of the website.
struct AboutWindowView: View {
    let updater: AppUpdater
    @Environment(AppearanceModel.self) private var appearance
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.openWindow) private var openWindow
    @State private var copied = false

    private let info = AboutInfo(infoDictionary: Bundle.main.infoDictionary)
    /// The window is always dark (the background is the dark one of the website), whatever the system look is.
    private var chrome: ChromePalette { ChromePalette(appearance.active(.dark, contrast)) }

    var body: some View {
        VStack(spacing: 14) {
            Image("Logo")
                .resizable()
                .scaledToFit()
                .frame(height: 56)
                .accessibilityLabel(Text(verbatim: "Note62"))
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
        .padding(.top, 40)
        .padding(.bottom, 24)
        .frame(width: 400)
        .fixedSize()
        .background(AboutBackground())
        .background(AboutWindowConfigurator())
        .windowMinimizeBehavior(.disabled)
        .environment(\.chrome, chrome)
        .environment(\.colorScheme, .dark)
        .tint(appearance.active(.dark, contrast).tint)
        .ignoresSafeArea()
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

/// The background of the website: an almost black base with a blue glow (radial gradient) in the lower part.
private struct AboutBackground: View {
    var body: some View {
        ZStack {
            Color(red: 0x0B / 255, green: 0x0B / 255, blue: 0x0D / 255)
            GeometryReader { proxy in
                RadialGradient(
                    stops: [
                        .init(color: Color(red: 0x1D / 255, green: 0x3D / 255, blue: 0x77 / 255), location: 0),
                        .init(color: Color(red: 0x15 / 255, green: 0x2B / 255, blue: 0x55 / 255), location: 0.3),
                        .init(color: Color(red: 0x12 / 255, green: 0x25 / 255, blue: 0x48 / 255), location: 0.5),
                        .init(color: Color(red: 0x0F / 255, green: 0x19 / 255, blue: 0x2F / 255), location: 0.7),
                        .init(color: Color(red: 0x0D / 255, green: 0x14 / 255, blue: 0x21 / 255), location: 0.85),
                        .init(color: Color(red: 0x0B / 255, green: 0x0B / 255, blue: 0x0D / 255), location: 1),
                    ],
                    center: UnitPoint(x: 0.5, y: 1.0),
                    startRadius: 0,
                    endRadius: max(proxy.size.width, proxy.size.height) * 0.9)
            }
        }
    }
}

/// Configures the window of the About view (only this one): dark appearance, transparent title bar, only the close
/// button. Minimizing is disabled on the view and dragging by the background on the scene (`Note62App`).
private struct AboutWindowConfigurator: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { ConfiguratorView() }

    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class ConfiguratorView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            window.appearance = NSAppearance(named: .darkAqua)
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.standardWindowButton(.miniaturizeButton)?.isHidden = true
            window.standardWindowButton(.zoomButton)?.isHidden = true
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
