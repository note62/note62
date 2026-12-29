import AppKit
import SharedUI
import SwiftUI
import ThemeKit

/// The "About Note62" window (docs/09): logo, version, copyright and the button of the voluntary support, centered
/// (Licenses and Website are items of the app menu).
/// A single fixed-size window without a title bar, always in the dark look on the glow background of the website.
struct AboutWindowView: View {
    @Environment(AppearanceModel.self) private var appearance
    @Environment(SupportModel.self) private var support
    @Environment(\.colorSchemeContrast) private var contrast

    private let info = AboutInfo(infoDictionary: Bundle.main.infoDictionary)
    /// The window is always dark (the background is the dark one of the website), whatever the system look is.
    private var chrome: ChromePalette { ChromePalette(appearance.activeDark(contrast)) }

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
            SupportAboutPart(model: support, palette: chrome).padding(.top, 6)
        }
        .padding(.horizontal, 28)
        // The fixed size of the window; the content is centered in it.
        .frame(width: 400, height: 260)
        // The background ignores the safe area itself: the window is taller than the content by the hidden title bar,
        // and a background kept inside the safe area leaves a strip of the window (white) under the content.
        .background(AboutBackground().ignoresSafeArea())
        .background(AboutWindowConfigurator())
        .windowMinimizeBehavior(.disabled)
        .environment(\.chrome, chrome)
        .environment(\.colorScheme, .dark)
        .tint(appearance.activeDark(contrast).tint)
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
        private var keyMonitor: Any?
        private var resignObserver: NSObjectProtocol?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            removeObservers()
            guard let window else { return }
            window.appearance = NSAppearance(named: .darkAqua)
            window.identifier = WindowAppearanceController.fixedAppearanceWindow
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.standardWindowButton(.miniaturizeButton)?.isHidden = true
            window.standardWindowButton(.zoomButton)?.isHidden = true
            // The base color of the background, so that no light window background shows under the content.
            window.isOpaque = true
            window.backgroundColor = NSColor(srgbRed: 0x0B / 255, green: 0x0B / 255, blue: 0x0D / 255, alpha: 1)
            // Escape closes the window (⌘W is the Close item of the File menu, which closes the key window).
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak window] event in
                guard let window, event.window === window, AboutDismissal.closes(onKeyCode: event.keyCode) else {
                    return event
                }
                window.performClose(nil)
                return nil
            }
            // Losing the key state (a click outside the window, into another window or application) closes it.
            resignObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didResignKeyNotification, object: window, queue: .main
            ) { [weak window] _ in
                MainActor.assumeIsolated {  // delivered on the main queue
                    guard let window, AboutDismissal.closesOnResignKey(isVisible: window.isVisible) else { return }
                    window.close()
                }
            }
        }

        private func removeObservers() {
            if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
            if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
            keyMonitor = nil
            resignObserver = nil
        }
    }
}

/// Replaces the system "About Note62" panel with the window above (one window: a second call only shows it) and adds
/// the Licenses and Website items below it ("Check for Updates…" of the direct build follows, `UpdateCommands`).
struct AboutCommands: Commands {
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openURL) private var openURL

    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button("About Note62") { openWindow(id: WindowID.about) }
            Button("Licenses") { openWindow(id: WindowID.licenses) }
            Button("Website") { openURL(AboutInfo.websiteURL) }
        }
        CommandGroup(after: .help) {
            Button("License") { openURL(AboutInfo.licenseURL) }
        }
    }
}
