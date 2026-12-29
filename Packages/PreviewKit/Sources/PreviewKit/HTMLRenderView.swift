import SwiftUI
import WebKit

/// The rendered HTML of a file of the vault in SwiftUI (see ``HTMLRenderer`` for what the page is not allowed to do).
/// `html` is the text of the editor, `path` the path of the file in the vault (relative files resolve from there).
#if os(macOS)
public struct HTMLRenderView: NSViewRepresentable {
    public let html: String
    public let path: String
    public let vaultRoot: URL?
    let protectedResources: ProtectedResourceLoader?
    /// Whether protected files can be read now; the page is drawn again when it changes.
    let protectedResourcesAreAvailable: Bool

    public init(
        html: String, path: String, vaultRoot: URL?, protectedResources: ProtectedResourceLoader? = nil,
        protectedResourcesAreAvailable: Bool = false
    ) {
        self.protectedResourcesAreAvailable = protectedResourcesAreAvailable
        self.protectedResources = protectedResources
        self.html = html
        self.path = path
        self.vaultRoot = vaultRoot
    }

    public func makeCoordinator() -> Coordinator { Coordinator() }

    public func makeNSView(context: Context) -> WKWebView {
        let renderer = HTMLRenderer(vaultRoot: vaultRoot)
        renderer.protectedResourceLoader = protectedResources
        context.coordinator.available = protectedResourcesAreAvailable
        context.coordinator.renderer = renderer
        renderer.render(html: html, path: path)
        return renderer.webView
    }

    public func updateNSView(_ nsView: WKWebView, context: Context) {
        context.coordinator.follow(protectedResourcesAreAvailable)
        context.coordinator.renderer?.render(html: html, path: path)
    }

    @MainActor public final class Coordinator {
        var renderer: HTMLRenderer?
        var available = false

        func follow(_ now: Bool) {
            guard now != available else { return }
            available = now
            renderer?.discardProtectedResources()
        }
    }
}
#else
public struct HTMLRenderView: UIViewRepresentable {
    public let html: String
    public let path: String
    public let vaultRoot: URL?
    let protectedResources: ProtectedResourceLoader?
    /// Whether protected files can be read now; the page is drawn again when it changes.
    let protectedResourcesAreAvailable: Bool

    public init(
        html: String, path: String, vaultRoot: URL?, protectedResources: ProtectedResourceLoader? = nil,
        protectedResourcesAreAvailable: Bool = false
    ) {
        self.protectedResourcesAreAvailable = protectedResourcesAreAvailable
        self.protectedResources = protectedResources
        self.html = html
        self.path = path
        self.vaultRoot = vaultRoot
    }

    public func makeCoordinator() -> Coordinator { Coordinator() }

    public func makeUIView(context: Context) -> WKWebView {
        let renderer = HTMLRenderer(vaultRoot: vaultRoot)
        renderer.protectedResourceLoader = protectedResources
        context.coordinator.available = protectedResourcesAreAvailable
        context.coordinator.renderer = renderer
        renderer.render(html: html, path: path)
        return renderer.webView
    }

    public func updateUIView(_ uiView: WKWebView, context: Context) {
        context.coordinator.follow(protectedResourcesAreAvailable)
        context.coordinator.renderer?.render(html: html, path: path)
    }

    @MainActor public final class Coordinator {
        var renderer: HTMLRenderer?
        var available = false

        func follow(_ now: Bool) {
            guard now != available else { return }
            available = now
            renderer?.discardProtectedResources()
        }
    }
}
#endif
