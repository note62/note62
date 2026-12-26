#if os(macOS)
import AppKit
import SwiftUI

/// Asks for the keyboard now and a few more times for a moment: the window may not be key yet, and a request that is
/// lost then is made by nobody else (#1303, #1392). The fields of the window under the menu bar icon use it.
@MainActor
public final class KeyboardRequest {
    private var task: Task<Void, Never>?

    public init() {}

    /// Calls `claim` for every try, until it returns false, ``cancel()`` is called or the next request replaces it.
    public func take(_ claim: @escaping @MainActor () -> Bool) {
        task?.cancel()
        task = Task { @MainActor in
            for delay in [0, 50, 150, 300, 500] {
                try? await Task.sleep(for: .milliseconds(delay))
                guard !Task.isCancelled, claim() else { return }
            }
        }
    }

    public func cancel() {
        task?.cancel()
    }
}

/// Behind a text field (as its background): a new value of `request` puts the caret into that field, `nil` leaves the
/// caret where it is. Once the field had it, it is taken again only while no text has it, so a click into another
/// part is not taken back.
public struct TextFieldKeyboard: NSViewRepresentable {
    private let request: Int?

    public init(request: Int?) {
        self.request = request
    }

    public func makeNSView(context: Context) -> NSView {
        let anchor = KeyboardAnchor()
        anchor.request = request
        return anchor
    }

    public func updateNSView(_ view: NSView, context: Context) {
        (view as? KeyboardAnchor)?.request = request
    }
}

private final class KeyboardAnchor: NSView {
    var request: Int? {
        didSet { if request != oldValue { take() } }
    }
    private let keyboard = KeyboardRequest()

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        take()
    }

    private func take() {
        guard request != nil, window != nil else { return keyboard.cancel() }
        var had = false
        keyboard.take { [weak self] in
            guard let self, let window else { return false }
            // Not laid out yet: the next try.
            guard let field = field(in: window.contentView), field.isEnabled else { return true }
            if field.currentEditor() == nil, !had || !(window.firstResponder is NSText) {
                window.makeFirstResponder(field)
            }
            had = had || field.currentEditor() != nil
            return true
        }
    }

    /// The editable text field this view lies behind.
    private func field(in view: NSView?) -> NSTextField? {
        guard let view else { return nil }
        let center = convert(NSPoint(x: bounds.midX, y: bounds.midY), to: nil)
        if let field = view as? NSTextField, field.isEditable, field.convert(field.bounds, to: nil).contains(center) {
            return field
        }
        return view.subviews.lazy.compactMap { self.field(in: $0) }.first
    }
}
#endif
