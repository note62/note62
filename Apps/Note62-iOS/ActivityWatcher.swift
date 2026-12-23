import SharedUI
import SwiftUI
import UIKit

/// Watches everything the person does in the window it is in, sheets and covers included, for the idle lock
/// (``LockActivity``): touches, the Pencil, the pointer and its scrolling, the keys of a hardware keyboard, and typed
/// or dictated text (the software keyboard is a window of the system, whose touches do not come here).
struct ActivityWatcher: UIViewRepresentable {
    func makeUIView(context: Context) -> UIView {
        _ = Self.textObservers
        let view = WatcherView()
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {}

    /// Once for the app: the notifications of every text field and view.
    @MainActor private static let textObservers: [any NSObjectProtocol] = [
        UITextField.textDidChangeNotification, UITextView.textDidChangeNotification,
    ].map { name in
        NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { LockActivity.shared.noted() }
        }
    }

    private final class WatcherView: UIView {
        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard let window, window.gestureRecognizers?.contains(where: { $0 is ActivityRecognizer }) != true
            else { return }
            window.addGestureRecognizer(ActivityRecognizer())
            window.addGestureRecognizer(ScrollActivityRecognizer())
        }
    }
}

/// Sees every touch and key press of the window and never recognizes anything, so that it takes and delays nothing.
private final class ActivityRecognizer: UIGestureRecognizer {
    init() {
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        // A finger and the Pencil in one sequence are both seen.
        requiresExclusiveTouchType = false
    }

    override func canPrevent(_ other: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by other: UIGestureRecognizer) -> Bool { false }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) { LockActivity.shared.noted() }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) { LockActivity.shared.noted() }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { end(with: event) }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { end(with: event) }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent) { LockActivity.shared.noted() }
    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent) { state = .failed }
    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent) { state = .failed }

    /// The recognizer is reset for the next touches once the last one is gone.
    private func end(with event: UIEvent) {
        LockActivity.shared.noted()
        let touching = event.touches(for: self)?.contains { $0.phase != .ended && $0.phase != .cancelled }
        if touching != true { state = .failed }
    }
}

/// Scrolling with a trackpad or a mouse wheel, which is no touch.
private final class ScrollActivityRecognizer: UIPanGestureRecognizer, UIGestureRecognizerDelegate {
    init() {
        super.init(target: nil, action: nil)
        addTarget(self, action: #selector(scrolled))
        allowedScrollTypesMask = .all
        allowedTouchTypes = []
        cancelsTouchesInView = false
        delegate = self
    }

    @objc private func scrolled() { LockActivity.shared.noted() }

    override func canPrevent(_ other: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by other: UIGestureRecognizer) -> Bool { false }

    func gestureRecognizer(
        _ recognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
    ) -> Bool { true }
}
