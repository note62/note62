import Foundation
import OSLog
import WebKit

#if os(macOS)
import AppKit
#endif

/// Where the web view is when a document is rendered or when it moves, for a preview that the log calls rendered
/// and shown while the user sees an empty area (issue #1022): which controller, which container, which window, its
/// size and whether anything hides it. Only numbers and flags are written, never a text or a path.
///
/// `log stream --predicate 'category == "external-open" || category == "preview-lifecycle"'`
extension PreviewController {
    /// The steps of opening a file from outside the vault (shared with SharedUI, one category for the whole way).
    public static let externalOpenLog = Logger(subsystem: "app.note62", category: "external-open")

    /// A short identity of an object for the log (not an address that means anything outside one run).
    static func logID(_ object: AnyObject?) -> String {
        guard let object else { return "none" }
        return String(UInt(bitPattern: ObjectIdentifier(object).hashValue) & 0xFFFFFF, radix: 16)
    }

    /// The place of the web view now, as one line of numbers and flags.
    var placement: String {
        let view = webView
        let container = Self.logID(view.superview)
        let size = "\(Int(view.frame.width))x\(Int(view.frame.height))"
        #if os(macOS)
        let window = view.window
        let number = window?.windowNumber ?? -1
        let name = window?.identifier?.rawValue ?? "none"
        let visible = window?.isVisible ?? false
        let key = window?.isKeyWindow ?? false
        let onScreen = window?.occlusionState.contains(.visible) ?? false
        return "controller \(Self.logID(self)), container \(container), window \(number) (\(name)), "
            + "visible \(visible), "
            + "key \(key), on screen \(onScreen), size \(size), hidden \(view.isHiddenOrHasHiddenAncestor), "
            + "alpha \(view.alphaValue), revealed \(isRevealed)"
        #else
        let attached = view.window != nil
        return "controller \(Self.logID(self)), container \(container), in window \(attached), size \(size), "
            + "hidden \(view.isHidden), alpha \(view.alpha), revealed \(isRevealed)"
        #endif
    }

    /// Writes the place of the web view; while the page shows a file from outside the vault, in `external-open`.
    func logPlacement(_ event: String) {
        let line = placement
        let log = tracesExternalOpen ? Self.externalOpenLog : Self.lifecycleLog
        log.notice("\(event, privacy: .public): \(line, privacy: .public)")
    }

    /// A render failed; for the card of a file from outside the vault, the error code goes to `external-open` too.
    func logUpdateFailure(_ error: Error) {
        log.error("preview update failed: \(String(describing: error), privacy: .public)")
        guard tracesExternalOpen else { return }
        let code = (error as NSError).code
        Self.externalOpenLog.error("preview failed, error \(code, privacy: .public)")
    }
}
