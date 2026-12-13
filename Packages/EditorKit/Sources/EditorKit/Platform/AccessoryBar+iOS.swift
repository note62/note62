#if canImport(UIKit) && !canImport(AppKit)
import GameController
import ThemeKit
import UIKit

/// The bar above the software keyboard (`inputAccessoryView`, docs/09): two pages of buttons that swipe
/// sideways and a button that hides the keyboard at the right. The colors come from the theme of the editor,
/// the size follows Dynamic Type. What a button does is `AccessoryAction`; this view only reports the tap.
@MainActor
final class AccessoryBar: UIView {
    /// Called with the action of the button that was tapped.
    var perform: ((AccessoryAction) -> Void)?

    private let scroll = UIScrollView()
    private let pages = UIStackView()
    private let divider = UIView()
    private let border = UIView()
    private var buttons: [(action: AccessoryAction, button: UIButton)] = []
    private var tint: UIColor = .label
    private let baseHeight: CGFloat = 44

    override init(frame: CGRect) {
        super.init(frame: frame)
        autoresizingMask = .flexibleHeight
        accessibilityLabel = NSLocalizedString("accessory.bar", bundle: .module, comment: "")
        accessibilityContainerType = .semanticGroup
        build()
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: AccessoryBar, _) in
            view.restyleButtons()
            view.invalidateIntrinsicContentSize()
        }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var intrinsicContentSize: CGSize {
        let scaled = UIFontMetrics(forTextStyle: .body).scaledValue(for: baseHeight, compatibleWith: traitCollection)
        return CGSize(width: UIView.noIntrinsicMetric, height: min(scaled, 72))
    }

    // MARK: Layout

    private func build() {
        scroll.isPagingEnabled = true
        scroll.showsHorizontalScrollIndicator = false
        scroll.bounces = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        pages.axis = .horizontal
        pages.distribution = .fillEqually
        pages.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(pages)

        let slots = AccessoryAction.pages.map(\.count).max() ?? 0
        for actions in AccessoryAction.pages {
            let page = UIStackView()
            page.axis = .horizontal
            page.distribution = .fillEqually
            for action in actions { page.addArrangedSubview(makeButton(action)) }
            // Short pages keep the width of the buttons of the longest one.
            for _ in actions.count..<slots { page.addArrangedSubview(UIView()) }
            pages.addArrangedSubview(page)
        }

        let dismiss = makeButton(.dismissKeyboard)
        dismiss.translatesAutoresizingMaskIntoConstraints = false
        for view in [border, divider] {
            view.translatesAutoresizingMaskIntoConstraints = false
            view.isAccessibilityElement = false
        }
        for view in [scroll, divider, dismiss, border] { addSubview(view) }
        let hairline = 1 / UIScreen.main.scale
        NSLayoutConstraint.activate([
            border.topAnchor.constraint(equalTo: topAnchor),
            border.leadingAnchor.constraint(equalTo: leadingAnchor),
            border.trailingAnchor.constraint(equalTo: trailingAnchor),
            border.heightAnchor.constraint(equalToConstant: hairline),
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor),
            divider.leadingAnchor.constraint(equalTo: scroll.trailingAnchor),
            divider.widthAnchor.constraint(equalToConstant: hairline),
            divider.centerYAnchor.constraint(equalTo: centerYAnchor),
            divider.heightAnchor.constraint(equalTo: heightAnchor, multiplier: 0.5),
            dismiss.leadingAnchor.constraint(equalTo: divider.trailingAnchor),
            dismiss.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor),
            dismiss.topAnchor.constraint(equalTo: topAnchor),
            dismiss.bottomAnchor.constraint(equalTo: bottomAnchor),
            dismiss.widthAnchor.constraint(equalTo: heightAnchor),
            pages.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            pages.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            pages.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            pages.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            pages.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor),
            pages.widthAnchor.constraint(
                equalTo: scroll.frameLayoutGuide.widthAnchor, multiplier: CGFloat(AccessoryAction.pages.count)),
        ])
        restyleButtons()
    }

    private func makeButton(_ action: AccessoryAction) -> UIButton {
        let button = UIButton(type: .system)
        button.accessibilityLabel = NSLocalizedString(action.labelKey, bundle: .module, comment: "")
        button.addAction(
            UIAction { [weak self] _ in self?.perform?(action) }, for: .touchUpInside)
        buttons.append((action, button))
        return button
    }

    // MARK: Style

    /// Takes the colors of the editor theme.
    func apply(style: EditorStyle) {
        backgroundColor = style.tokens[.chrome].platformColor
        border.backgroundColor = style.tokens[.border].platformColor
        divider.backgroundColor = style.tokens[.border].platformColor
        tint = style.tokens[.text].platformColor
        restyleButtons()
    }

    private func restyleButtons() {
        let metrics = UIFontMetrics(forTextStyle: .body)
        let font = metrics.scaledFont(
            for: .monospacedSystemFont(ofSize: 15, weight: .medium), maximumPointSize: 26,
            compatibleWith: traitCollection)
        for (action, button) in buttons {
            var configuration = UIButton.Configuration.plain()
            configuration.baseForegroundColor = tint
            configuration.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 2, bottom: 0, trailing: 2)
            if let title = action.title {
                configuration.attributedTitle = AttributedString(
                    title, attributes: AttributeContainer([.font: font]))
                configuration.titleLineBreakMode = .byClipping
            } else if let symbol = action.symbol {
                configuration.image = UIImage(systemName: symbol)
                configuration.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(
                    textStyle: .body, scale: .medium)
            }
            button.configuration = configuration
        }
    }

    /// Greys out undo and redo when there is nothing to undo or redo.
    func update(canUndo: Bool, canRedo: Bool) {
        for (action, button) in buttons {
            switch action {
            case .undo: button.isEnabled = canUndo
            case .redo: button.isEnabled = canRedo
            default: break
            }
        }
    }
}

/// Removes its notification observers when it goes away.
final class ObserverBag: @unchecked Sendable {
    private var tokens: [NSObjectProtocol]
    init(_ tokens: [NSObjectProtocol]) { self.tokens = tokens }
    deinit { for token in tokens { NotificationCenter.default.removeObserver(token) } }
}

/// Whether a hardware keyboard is attached. The bar is for the software keyboard: with a hardware keyboard
/// iOS would show it as a strip floating over the text.
@MainActor
enum HardwareKeyboard {
    static var isConnected: Bool { GCKeyboard.coalesced != nil }

    /// Calls `handler` whenever a hardware keyboard is attached or removed, until the result is released.
    static func observe(_ handler: @escaping @MainActor () -> Void) -> ObserverBag {
        ObserverBag(
            [NSNotification.Name.GCKeyboardDidConnect, .GCKeyboardDidDisconnect].map { name in
                NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                    MainActor.assumeIsolated { handler() }
                }
            })
    }
}
#endif
