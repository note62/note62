import AppKit
import SharedUI
import SwiftUI

/// The question before typed text that cannot be written is discarded: on a switch or a close of the vault, and on the
/// close of a window (docs/09).
@MainActor
enum LeaveQuestion {
    static func discards(_ notes: [String]) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = LeaveText.title
        alert.informativeText = LeaveText.message(notes)
        alert.addButton(withTitle: LeaveText.stay)
        alert.addButton(withTitle: LeaveText.discard)
        return alert.runModal() == .alertSecondButtonReturn
    }
}

/// Asks before the window it is in closes. SwiftUI has its own window delegate, so this one stands before it and
/// passes everything else on.
struct WindowCloseGuard: NSViewRepresentable {
    let model: AppModel

    func makeNSView(context: Context) -> Probe {
        let view = Probe()
        view.model = model
        return view
    }

    func updateNSView(_ view: Probe, context: Context) { view.install() }

    /// The window that shows `model`.
    static func window(of model: AppModel) -> NSWindow? {
        // A closed window may still be listed, and its model shown in a new one.
        let windows = NSApp.windows.filter { ($0.delegate as? CloseDelegate)?.model === model }
        return windows.first { $0.isVisible || $0.isMiniaturized } ?? windows.first
    }

    final class Probe: NSView {
        var model: AppModel?
        private var closeDelegate: CloseDelegate?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            install()
        }

        func install() {
            guard let window, let model, !(window.delegate is CloseDelegate) else { return }
            let delegate = CloseDelegate(model: model, next: window.delegate)
            closeDelegate = delegate
            window.delegate = delegate
        }
    }

    final class CloseDelegate: NSObject, NSWindowDelegate {
        fileprivate let model: AppModel
        nonisolated(unsafe) private weak var next: (any NSWindowDelegate)?

        init(model: AppModel, next: (any NSWindowDelegate)?) {
            self.model = model
            self.next = next
        }

        func windowShouldClose(_ sender: NSWindow) -> Bool {
            guard model.mayCloseWindow(confirmDiscard: LeaveQuestion.discards) else { return false }
            return next?.windowShouldClose?(sender) ?? true
        }

        nonisolated override func responds(to selector: Selector!) -> Bool {
            super.responds(to: selector) || next?.responds(to: selector) == true
        }

        nonisolated override func forwardingTarget(for selector: Selector!) -> Any? {
            next?.responds(to: selector) == true ? next : super.forwardingTarget(for: selector)
        }
    }
}
