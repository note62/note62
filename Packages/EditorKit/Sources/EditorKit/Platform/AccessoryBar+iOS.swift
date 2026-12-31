#if canImport(UIKit) && !canImport(AppKit)
import GameController
import IconKit
import IconKitUI
import ThemeKit
import UIKit

/// The bar above the software keyboard (`inputAccessoryView`, docs/09): pages of buttons that swipe sideways
/// and a button that hides the keyboard at the right. A button is at least 44 pt wide, so a page holds as many
/// buttons as fit and a long page of `AccessoryAction.pages` continues on the next one. The colors come from
/// the theme of the editor, the size follows Dynamic Type. What a button does is `AccessoryAction`; this view
/// only reports the tap.
@MainActor
final class AccessoryBar: UIView, UIScrollViewDelegate {
    /// Called with the action of the button that was tapped.
    var perform: ((AccessoryAction) -> Void)?
    /// Called when the "Pick Date" suggestion is tapped.
    var pickDate: (() -> Void)?
    /// Called when the text size or the height of the screen changed (the suggestions are laid out again).
    var sizeChanged: (() -> Void)?

    /// The list of suggestions stands over the buttons, in an area of its own height (none without a list).
    private let listArea = UIView()
    private var listHeight: NSLayoutConstraint?
    private let scroll = UIScrollView()
    private let pages = UIStackView()
    private let pageControl = UIPageControl()
    private let divider = UIView()
    private let border = UIView()
    /// The suggestion after a typed `@` (docs/07): in place of the pages, like the suggestions of the keyboard.
    private let suggestion = UIButton(type: .system)
    private var hairlines: [NSLayoutConstraint] = []
    private var buttons: [AccessoryAction: UIButton] = [:]
    private var tint: UIColor = .label
    private var buttonsPerPage = 0
    /// Whether the file is source text: it gets fewer buttons.
    var isPlainText = false {
        didSet {
            guard isPlainText != oldValue, buttonsPerPage > 0 else { return }
            layoutPages(perPage: buttonsPerPage)
        }
    }
    private let baseHeight: CGFloat = 44
    private let minimumButtonWidth: CGFloat = 44

    override init(frame: CGRect) {
        super.init(frame: frame)
        autoresizingMask = .flexibleHeight
        accessibilityLabel = NSLocalizedString("accessory.bar", bundle: .module, comment: "")
        accessibilityContainerType = .semanticGroup
        addInteraction(UILargeContentViewerInteraction())
        build()
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: AccessoryBar, _) in
            view.restyleButtons()
            view.invalidateIntrinsicContentSize()
            view.sizeChanged?()
        }
        registerForTraitChanges([UITraitVerticalSizeClass.self]) { (view: AccessoryBar, _) in view.sizeChanged?() }
        registerForTraitChanges([UITraitDisplayScale.self]) { (view: AccessoryBar, _) in view.updateHairlines() }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var intrinsicContentSize: CGSize {
        let scaled = UIFontMetrics(forTextStyle: .body).scaledValue(for: baseHeight, compatibleWith: traitCollection)
        return CGSize(width: UIView.noIntrinsicMetric, height: min(scaled, 72) + (listHeight?.constant ?? 0))
    }

    /// Shows `list` over the buttons. Returns `true` when the bar got another height.
    @discardableResult
    func showSuggestions(_ list: UIView, height: CGFloat) -> Bool {
        if list.superview !== listArea {
            list.frame = listArea.bounds
            list.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            list.translatesAutoresizingMaskIntoConstraints = true
            listArea.addSubview(list)
        }
        return setListHeight(height)
    }

    func hideSuggestions() {
        for view in listArea.subviews { view.removeFromSuperview() }
        setListHeight(0)
    }

    @discardableResult
    private func setListHeight(_ height: CGFloat) -> Bool {
        guard let listHeight, listHeight.constant != height else { return false }
        listHeight.constant = height
        invalidateIntrinsicContentSize()
        return true
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let perPage = max(1, Int(scroll.bounds.width / minimumButtonWidth))
        if scroll.bounds.width > 0, perPage != buttonsPerPage { layoutPages(perPage: perPage) }
    }

    // MARK: Layout

    private func build() {
        scroll.isPagingEnabled = true
        scroll.showsHorizontalScrollIndicator = false
        scroll.bounces = false
        scroll.delegate = self
        scroll.translatesAutoresizingMaskIntoConstraints = false
        pages.axis = .horizontal
        pages.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(pages)

        for action in AccessoryAction.allCases { buttons[action] = makeButton(action) }
        guard let dismiss = buttons[.dismissKeyboard] else { return }
        dismiss.translatesAutoresizingMaskIntoConstraints = false
        for view in [border, divider] {
            view.translatesAutoresizingMaskIntoConstraints = false
            view.isAccessibilityElement = false
        }
        // The dots only hint at the other pages (VoiceOver reaches them by moving on); they take no touches.
        pageControl.translatesAutoresizingMaskIntoConstraints = false
        pageControl.isUserInteractionEnabled = false
        pageControl.accessibilityElementsHidden = true
        pageControl.transform = CGAffineTransform(scaleX: 0.6, y: 0.6)
        let pickDate = NSLocalizedString("accessory.pickDate", bundle: .module, comment: "")
        suggestion.accessibilityLabel = pickDate
        suggestion.showsLargeContentViewer = true
        suggestion.largeContentTitle = pickDate
        suggestion.isHidden = true
        suggestion.translatesAutoresizingMaskIntoConstraints = false
        suggestion.addAction(UIAction { [weak self] _ in self?.pickDate?() }, for: .touchUpInside)
        listArea.translatesAutoresizingMaskIntoConstraints = false
        for view in [listArea, scroll, suggestion, divider, dismiss, border, pageControl] { addSubview(view) }
        let listHeight = listArea.heightAnchor.constraint(equalToConstant: 0)
        self.listHeight = listHeight
        let borderHeight = border.heightAnchor.constraint(equalToConstant: 1)
        let dividerWidth = divider.widthAnchor.constraint(equalToConstant: 1)
        hairlines = [borderHeight, dividerWidth]
        NSLayoutConstraint.activate([
            borderHeight, dividerWidth,
            border.topAnchor.constraint(equalTo: topAnchor),
            border.leadingAnchor.constraint(equalTo: leadingAnchor),
            border.trailingAnchor.constraint(equalTo: trailingAnchor),
            listHeight,
            listArea.topAnchor.constraint(equalTo: topAnchor),
            listArea.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor),
            listArea.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: listArea.bottomAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor),
            divider.leadingAnchor.constraint(equalTo: scroll.trailingAnchor),
            divider.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
            divider.heightAnchor.constraint(equalTo: scroll.heightAnchor, multiplier: 0.5),
            dismiss.leadingAnchor.constraint(equalTo: divider.trailingAnchor),
            dismiss.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor),
            dismiss.topAnchor.constraint(equalTo: scroll.topAnchor),
            dismiss.bottomAnchor.constraint(equalTo: bottomAnchor),
            dismiss.widthAnchor.constraint(greaterThanOrEqualToConstant: minimumButtonWidth),
            dismiss.widthAnchor.constraint(equalTo: scroll.heightAnchor).withPriority(.defaultHigh),
            pages.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            pages.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            pages.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            pages.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            pages.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor),
            suggestion.topAnchor.constraint(equalTo: scroll.topAnchor),
            suggestion.bottomAnchor.constraint(equalTo: scroll.bottomAnchor),
            suggestion.leadingAnchor.constraint(equalTo: scroll.leadingAnchor),
            suggestion.trailingAnchor.constraint(equalTo: scroll.trailingAnchor),
            pageControl.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
            pageControl.bottomAnchor.constraint(equalTo: bottomAnchor, constant: 4),
        ])
        updateHairlines()
        restyleButtons()
        followIconLines()
    }

    /// Fills the pages: the pages of `AccessoryAction.pages`, each cut into pieces of `perPage` buttons. Pieces
    /// with fewer buttons keep the width of the others.
    private func layoutPages(perPage: Int) {
        buttonsPerPage = perPage
        for view in pages.arrangedSubviews {
            pages.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        for group in AccessoryAction.pages(isPlainText: isPlainText) {
            for start in stride(from: 0, to: group.count, by: perPage) {
                let page = UIStackView()
                page.axis = .horizontal
                page.distribution = .fillEqually
                let chunk = group[start..<min(start + perPage, group.count)]
                for action in chunk {
                    if let button = buttons[action] { page.addArrangedSubview(button) }
                }
                for _ in chunk.count..<perPage { page.addArrangedSubview(UIView()) }
                pages.addArrangedSubview(page)
                page.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor).isActive = true
            }
        }
        pageControl.numberOfPages = pages.arrangedSubviews.count
        pageControl.hidesForSinglePage = true
        scroll.contentOffset = .zero
        pageControl.currentPage = 0
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard scrollView.bounds.width > 0 else { return }
        pageControl.currentPage = Int((scrollView.contentOffset.x / scrollView.bounds.width).rounded())
    }

    private func updateHairlines() {
        let width = 1 / max(1, traitCollection.displayScale)
        for constraint in hairlines { constraint.constant = width }
    }

    private func makeButton(_ action: AccessoryAction) -> UIButton {
        let button = UIButton(type: .system)
        let label = NSLocalizedString(action.labelKey, bundle: .module, comment: "")
        button.accessibilityLabel = label
        button.showsLargeContentViewer = true
        button.largeContentTitle = label
        button.addAction(
            UIAction { [weak self] _ in self?.perform?(action) }, for: .touchUpInside)
        return button
    }

    // MARK: Style

    /// Takes the colors of the editor theme.
    func apply(style: EditorStyle) {
        backgroundColor = style.tokens[.chrome].platformColor
        border.backgroundColor = style.tokens[.border].platformColor
        divider.backgroundColor = style.tokens[.border].platformColor
        tint = style.tokens[.text].platformColor
        pageControl.currentPageIndicatorTintColor = tint
        pageControl.pageIndicatorTintColor = tint.withAlphaComponent(0.3)
        restyleButtons()
    }

    /// Draws the buttons again whenever the theme changes the lines of the icons.
    private func followIconLines() {
        withObservationTracking {
            _ = CurrentIconLines.shared.lines
        } onChange: { [weak self] in
            // It comes before the change.
            Task { @MainActor in
                self?.followIconLines()
                self?.restyleButtons()
            }
        }
    }

    private func restyleButtons() {
        let lines = CurrentIconLines.shared.lines
        let metrics = UIFontMetrics(forTextStyle: .body)
        let font = metrics.scaledFont(
            for: .monospacedSystemFont(ofSize: 15, weight: .medium), maximumPointSize: 26,
            compatibleWith: traitCollection)
        let iconSize = min(metrics.scaledValue(for: 20, compatibleWith: traitCollection).rounded(), 34)
        for (action, button) in buttons {
            var configuration = UIButton.Configuration.plain()
            configuration.baseForegroundColor = tint
            configuration.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 2, bottom: 0, trailing: 2)
            if let title = action.title {
                configuration.attributedTitle = AttributedString(
                    title, attributes: AttributeContainer([.font: font]))
                configuration.titleLineBreakMode = .byClipping
            } else if let symbol = action.symbol {
                // The icons are images of the asset catalog, not symbols: they grow with the text size by hand.
                configuration.image = symbol.uiImage(size: iconSize, lines: lines)
                // The viewer enlarges the image: the one of the bundle is a vector, a drawn one has to be large.
                button.largeContentImage = lines == .standard ? symbol.uiImage : symbol.uiImage(size: 96, lines: lines)
            }
            button.configuration = configuration
        }
        let titleFont = metrics.scaledFont(
            for: .systemFont(ofSize: 16, weight: .medium), maximumPointSize: 28, compatibleWith: traitCollection)
        var configuration = UIButton.Configuration.plain()
        configuration.baseForegroundColor = tint
        configuration.attributedTitle = AttributedString(
            NSLocalizedString("accessory.pickDate", bundle: .module, comment: ""),
            attributes: AttributeContainer([.font: titleFont]))
        configuration.image = AppIcon.calendar.uiImage(size: iconSize, lines: lines)
        configuration.imagePadding = 8
        suggestion.configuration = configuration
    }

    /// Shows the "Pick Date" suggestion in place of the pages of buttons (a `@` was typed), or the pages again.
    func showPickDate(_ shown: Bool) {
        guard suggestion.isHidden == shown else { return }
        suggestion.isHidden = !shown
        scroll.isHidden = shown
        pageControl.isHidden = shown
    }

    /// Greys out the buttons that would do nothing at the selection (`unavailable`), and undo and redo when there
    /// is nothing to undo or redo.
    func update(canUndo: Bool, canRedo: Bool, unavailable: Set<AccessoryAction>) {
        for (action, button) in buttons {
            switch action {
            case .undo: button.isEnabled = canUndo
            case .redo: button.isEnabled = canRedo
            default: button.isEnabled = !unavailable.contains(action)
            }
        }
    }
}

extension NSLayoutConstraint {
    fileprivate func withPriority(_ priority: UILayoutPriority) -> NSLayoutConstraint {
        self.priority = priority
        return self
    }
}

/// Removes its notification observers when it goes away.
final class ObserverBag: @unchecked Sendable {
    private let tokens: [NSObjectProtocol]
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
