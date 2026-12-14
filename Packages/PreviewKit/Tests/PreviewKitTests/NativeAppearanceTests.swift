import Testing

@testable import PreviewKit

#if os(macOS)
import AppKit

/// The page can be light in a dark window and the other way round: the web view (scrollers, menu) follows the scheme
/// of the page, not the window around it.
@MainActor
@Suite struct NativeAppearanceTests {
    @Test func webViewFollowsTheSchemeOfThePage() {
        let controller = PreviewController()
        controller.setTheme(PreviewTheme(), colorScheme: .dark)
        #expect(controller.webView.appearance?.name == .darkAqua)
        controller.setTheme(PreviewTheme(), colorScheme: .light)
        #expect(controller.webView.appearance?.name == .aqua)
        controller.setTheme(PreviewTheme(), colorScheme: .system)
        #expect(controller.webView.appearance == nil)
    }
}
#endif
