#if canImport(UIKit) && !canImport(AppKit)
import UIKit

/// A text view that colors the round corners of its keyboard: what `EditorTextView` is made on.
class KeyboardCornersTextView: UITextView {
    private(set) lazy var keyboardCorners = KeyboardCornerFill(textView: self)

    override var inputAccessoryView: UIView? {
        didSet { keyboardCorners.refresh() }
    }

    @discardableResult
    override func becomeFirstResponder() -> Bool {
        defer { keyboardCorners.refresh() }
        return super.becomeFirstResponder()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        keyboardCorners.refresh()
    }
}

/// The color of the bar behind the software keyboard (#1362). The keyboard of iOS has round top corners and shows
/// the window of the app in them; this lies over that window from the top of the keyboard (the bar of the editor
/// included) to the bottom edge, so the bar runs into the keyboard. It follows the keyboard layout guide: it goes
/// with a keyboard that is dragged away and has no height without a docked keyboard (none, or a floating one).
///
/// It is there only for the keyboard of the editor with its bar: not with a hardware keyboard and not for the
/// keyboard of another field. It stays while the keyboard of the editor slides away, so nothing flashes.
@MainActor
final class KeyboardCornerFill: UIView {
    /// The colored part.
    let strip = UIView()
    private weak var textView: UITextView?
    private var observers: ObserverBag?

    init(textView: UITextView) {
        self.textView = textView
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
        autoresizingMask = [.flexibleWidth, .flexibleHeight]
        // Without a keyboard the guide is at the bottom edge, not at the safe area: nothing is colored then.
        keyboardLayoutGuide.usesBottomSafeArea = false
        strip.translatesAutoresizingMaskIntoConstraints = false
        addSubview(strip)
        NSLayoutConstraint.activate([
            strip.topAnchor.constraint(equalTo: keyboardLayoutGuide.topAnchor),
            strip.bottomAnchor.constraint(equalTo: bottomAnchor),
            strip.leadingAnchor.constraint(equalTo: leadingAnchor),
            strip.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
        observers = ObserverBag([
            observe(UIResponder.keyboardWillShowNotification) { $0.refresh() },
            observe(UIResponder.keyboardDidHideNotification) { $0.keyboardDidHide() },
        ])
    }

    private func observe(
        _ name: Notification.Name, _ handler: @escaping @MainActor (KeyboardCornerFill) -> Void
    ) -> NSObjectProtocol {
        NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if let self { handler(self) } }
        }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private var isWanted: Bool {
        guard let textView else { return false }
        return textView.isFirstResponder && textView.inputAccessoryView != nil
    }

    /// The editor got the keyboard, its bar changed, or a keyboard is coming (maybe that of another field).
    func refresh() {
        guard isWanted, let window = textView?.window else { return remove() }
        guard superview !== window else { return }
        frame = window.bounds
        window.addSubview(self)
    }

    /// The keyboard is gone. Not sooner: the corners keep the color while it slides away.
    private func keyboardDidHide() {
        if !isWanted { remove() }
    }

    func remove() {
        removeFromSuperview()
    }
}
#endif
