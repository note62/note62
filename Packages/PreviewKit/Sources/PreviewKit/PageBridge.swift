import Foundation
import WebKit

/// The page's side of the bridge: receives its messages and decides on navigation. A separate object, because
/// `WKUserContentController` retains its handlers and the web view only weakly holds its delegate.
@MainActor
final class PageBridge: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
    static let name = "note62"
    static let diagnosticsScript = """
        (function () {
          const post = (o) => window.webkit.messageHandlers.note62.postMessage(o);
          const report = (text) => post({type: 'console', text: text});
          window.addEventListener('error', (e) =>
            report('error: ' + e.message + ' @' + (e.filename || '') + ':' + e.lineno));
          window.addEventListener('unhandledrejection', (e) =>
            report('rejection: ' + ((e.reason && e.reason.message) || e.reason)));
          document.addEventListener('securitypolicyviolation', (e) =>
            report('csp: ' + e.violatedDirective + ' ' + e.blockedURI));
          const original = console.error;
          console.error = function () {
            report('console.error: ' + Array.from(arguments).join(' '));
            original.apply(console, arguments);
          };
        })();
        """

    weak var controller: PreviewController?

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        // Only the preview page itself may talk to the host; a frame (e.g. an embedded vault file) may not.
        guard let parsed = BridgeMessage.parse(message.body, isMainFrame: message.frameInfo.isMainFrame) else { return }
        controller?.handle(parsed)
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        let allowed = PreviewController.allowsNavigation(
            to: action.request.url, current: webView.url, isMainFrame: action.targetFrame?.isMainFrame ?? true)
        return allowed ? .allow : .cancel
    }

    func webView(
        _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error
    ) {
        controller?.pageLoadFailed(error)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        controller?.pageLoadFailed(error)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        controller?.pageProcessTerminated()
    }
}
