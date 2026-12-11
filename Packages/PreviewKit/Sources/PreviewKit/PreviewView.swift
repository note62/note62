import SwiftUI
import WebKit

#if os(macOS)
/// The preview of a note in SwiftUI: the web view of a `PreviewController`. The controller belongs to the
/// host (one per open note or tab); the view only shows it.
public struct PreviewView: NSViewRepresentable {
    public let controller: PreviewController

    public init(controller: PreviewController) {
        self.controller = controller
    }

    public func makeNSView(context: Context) -> WKWebView {
        controller.webView
    }

    public func updateNSView(_ nsView: WKWebView, context: Context) {}
}
#else
/// The preview of a note in SwiftUI: the web view of a `PreviewController`. The controller belongs to the
/// host (one per open note or tab); the view only shows it.
public struct PreviewView: UIViewRepresentable {
    public let controller: PreviewController

    public init(controller: PreviewController) {
        self.controller = controller
    }

    public func makeUIView(context: Context) -> WKWebView {
        controller.webView
    }

    public func updateUIView(_ uiView: WKWebView, context: Context) {}
}
#endif
