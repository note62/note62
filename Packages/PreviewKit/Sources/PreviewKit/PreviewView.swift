import SwiftUI
import WebKit

#if os(macOS)
import AppKit
typealias PlatformView = NSView
#else
import UIKit
typealias PlatformView = UIView
#endif

/// Holds the web view of the current controller. SwiftUI may give the same view a different controller (another
/// note, another tab): the container then swaps the web view it shows.
final class PreviewContainerView: PlatformView {
    private(set) weak var shown: WKWebView?
    /// The controller of the web view shown, for the log of where it is (issue #1022).
    private weak var controller: PreviewController?

    func show(_ controller: PreviewController) {
        self.controller = controller
        let moved = show(controller.webView)
        if moved { controller.logPlacement("web view placed") }
    }

    #if os(macOS)
    // The container (with the web view) came into a window or left it: the log says which one.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let controller, shown === controller.webView { controller.logPlacement("container moved to window") }
    }
    #endif

    @discardableResult
    func show(_ webView: WKWebView) -> Bool {
        guard shown !== webView || webView.superview !== self else { return false }
        shown?.removeFromSuperview()
        webView.removeFromSuperview()
        webView.frame = bounds
        #if os(macOS)
        webView.autoresizingMask = [.width, .height]
        #else
        webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        #endif
        addSubview(webView)
        shown = webView
        return true
    }
}

#if os(macOS)
/// The preview of a note in SwiftUI: the web view of a `PreviewController`. The controller belongs to the
/// host (one per open note or tab); the view only shows it, and follows when the controller changes.
public struct PreviewView: NSViewRepresentable {
    public let controller: PreviewController

    public init(controller: PreviewController) {
        self.controller = controller
    }

    public func makeNSView(context: Context) -> NSView {
        let container = PreviewContainerView()
        container.show(controller)
        return container
    }

    public func updateNSView(_ nsView: NSView, context: Context) {
        (nsView as? PreviewContainerView)?.show(controller)
    }
}
#else
/// The preview of a note in SwiftUI: the web view of a `PreviewController`. The controller belongs to the
/// host (one per open note or tab); the view only shows it, and follows when the controller changes.
public struct PreviewView: UIViewRepresentable {
    public let controller: PreviewController

    public init(controller: PreviewController) {
        self.controller = controller
    }

    public func makeUIView(context: Context) -> UIView {
        let container = PreviewContainerView()
        container.show(controller)
        return container
    }

    public func updateUIView(_ uiView: UIView, context: Context) {
        (uiView as? PreviewContainerView)?.show(controller)
    }
}
#endif
