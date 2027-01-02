import SharedUI
import SwiftUI
import UIKit

// The three screens of a place of the phone beside each other (docs/09, "Three screens"). `PhonePagesModel` decides
// about the moves; here is the layout and the finger. Notes with Today and Home uses it (#1729).

extension EnvironmentValues {
    /// Whether the screen is the one in front. The ones beside it are alive too, so what belongs to a visible screen
    /// follows this and not `onAppear`.
    @Entry var isFrontPage = true
}

struct PhonePagesView<ListScreen: View, ContentScreen: View, PanelScreen: View>: View {
    let model: PhonePagesModel
    /// Removes the last pushed screen of a page (the escape of VoiceOver).
    let pop: (PhonePage) -> Void
    @ViewBuilder let list: ListScreen
    @ViewBuilder let content: ContentScreen
    @ViewBuilder let panel: PanelScreen
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.isPlaceShown) private var isPlaceShown
    @State private var keyboardIsUp = false
    /// Which page is on screen; between two whole numbers while they move.
    @State private var position: CGFloat?

    private var shownPosition: CGFloat { position ?? CGFloat(model.front.rawValue) }

    var body: some View {
        GeometryReader { proxy in
            // With the insets of the sides, so that nothing of a page beside stays in them in landscape.
            let insets = proxy.safeAreaInsets
            let width = proxy.size.width + insets.leading + insets.trailing
            ZStack {
                page(.list, width: width) { list }
                page(.content, width: width) { content }
                page(.panel, width: width) { panel }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .gesture(
                PagePan(
                    model: model, position: $position, width: width,
                    leftInset: layoutDirection == .rightToLeft ? insets.trailing : insets.leading,
                    rightToLeft: layoutDirection == .rightToLeft, keyboardIsUp: keyboardIsUp,
                    isEnabled: isPlaceShown))
        }
        .modifier(KeyboardPresence(isShown: $keyboardIsUp))
        .accessibilityElement(children: .contain)
        .accessibilityAction(.escape) { model.goBack(pop: pop) }
        .onChange(of: model.arrival) { _, arrival in arrive(arrival) }
        .onAppear(perform: stop)
        .onDisappear(perform: stop)
    }

    private func page(_ page: PhonePage, width: CGFloat, @ViewBuilder view: () -> some View) -> some View {
        let distance = CGFloat(page.rawValue) - shownPosition
        let isFront = page == model.front
        return view()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .environment(\.isFrontPage, isFront)
            .offset(x: reduceMotion ? 0 : distance * width * (layoutDirection == .rightToLeft ? -1 : 1))
            .opacity(reduceMotion ? max(0, 1 - abs(distance)) : 1)
            .zIndex(isFront ? 1 : 0)
            .allowsHitTesting(isFront && !model.isArriving)
            .accessibilityHidden(!isFront)
    }

    private func arrive(_ arrival: Int) {
        let target = CGFloat(model.front.rawValue)
        let changes = position != target
        guard model.isAnimated else {
            position = target
            model.arrived(arrival)
            return
        }
        withAnimation(.snappy(duration: 0.3)) {
            position = target
        } completion: {
            model.arrived(arrival)
            if changes, isPlaceShown, arrival == model.arrival {
                AccessibilityNotification.ScreenChanged().post()
            }
        }
    }

    private func stop() {
        model.stopMoving()
        position = CGFloat(model.front.rawValue)
    }
}

/// The finger over the pages. A recognizer of UIKit, because its delegate can refuse a vertical movement at its
/// beginning and can wait for the scroll views inside.
private struct PagePan: UIGestureRecognizerRepresentable {
    let model: PhonePagesModel
    @Binding var position: CGFloat?
    let width: CGFloat
    let leftInset: CGFloat
    let rightToLeft: Bool
    let keyboardIsUp: Bool
    let isEnabled: Bool

    func makeCoordinator(converter: CoordinateSpaceConverter) -> PagePanDelegate {
        PagePanDelegate(pan: self, converter: converter)
    }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let recognizer = UIPanGestureRecognizer()
        recognizer.maximumNumberOfTouches = 1
        recognizer.delegate = context.coordinator
        recognizer.isEnabled = isEnabled
        return recognizer
    }

    func updateUIGestureRecognizer(_ recognizer: UIPanGestureRecognizer, context: Context) {
        context.coordinator.pan = self
        if recognizer.isEnabled != isEnabled { recognizer.isEnabled = isEnabled }
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        switch recognizer.state {
        case .began:
            guard let finger = context.coordinator.finger, model.beginFinger(finger) else { return }
            context.coordinator.takeTouch(from: recognizer)
            // The way to the recognition is not a part of the move, so the page does not jump.
            recognizer.setTranslation(.zero, in: recognizer.view)
        case .changed:
            guard let way = signOfMove else { return }
            let part = width > 0 ? recognizer.translation(in: recognizer.view).x * way / width : 0
            position = CGFloat(model.front.rawValue) + pageStep * min(max(part, 0), 1)
        case .ended:
            guard let way = signOfMove else { return }
            model.endFinger(
                completes: PhoneSwipe.completes(
                    distance: recognizer.translation(in: recognizer.view).x * way,
                    speed: recognizer.velocity(in: recognizer.view).x * way, width: width))
        case .cancelled, .failed:
            model.endFinger(completes: false)
        default:
            break
        }
    }

    /// 1 to the next page, -1 to the previous one.
    private var pageStep: CGFloat { (model.uncovered?.rawValue ?? 0) > model.front.rawValue ? 1 : -1 }

    /// The sign of a movement on the x axis that goes on with the move; nil without a move.
    private var signOfMove: CGFloat? {
        model.uncovered == nil ? nil : -pageStep * (rightToLeft ? -1 : 1)
    }
}

@MainActor
private final class PagePanDelegate: NSObject, UIGestureRecognizerDelegate {
    var pan: PagePan
    /// The finger that may begin.
    private(set) var finger: PhoneFinger?
    private let converter: PagePan.CoordinateSpaceConverter
    private var startsAtEdge = false
    private var isOverSidewaysScroll = false
    private var textIsSelected = false
    private var isOverPushedScreen = false
    private weak var touch: UITouch?
    private var start: TimeInterval = 0

    init(pan: PagePan, converter: PagePan.CoordinateSpaceConverter) {
        self.pan = pan
        self.converter = converter
    }

    /// A finger that cannot change the screen in any direction is left to the views inside from the start.
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        let x = converter.convert(globalPoint: touch.location(in: nil)).x
        // The local origin is inside the safe area, the edge is the one of the screen.
        startsAtEdge = PhoneSwipe.startsAtEdge(
            x: x + pan.leftInset, width: pan.width, rightToLeft: pan.rightToLeft)
        isOverSidewaysScroll = sequence(first: touch.view, next: { $0?.superview })
            .contains { ($0 as? UIScrollView)?.scrollsSideways == true }
        textIsSelected = UIResponder.hasSelectedText
        isOverPushedScreen = (touch.view?.navigation?.viewControllers.count ?? 0) > 1
        (self.touch, start) = (touch, touch.timestamp)
        return PhoneFinger.Way.allCases.contains { pan.model.target(of: finger($0)) != nil }
    }

    /// The direction at the beginning decides; a vertical movement fails here and the scroll goes on alone.
    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        finger = nil
        // A long press may have selected a text since the touch.
        textIsSelected = textIsSelected || UIResponder.hasSelectedText
        guard let recognizer = gestureRecognizer as? UIPanGestureRecognizer else { return false }
        let moved = recognizer.translation(in: recognizer.view)
        let movement = moved == .zero ? recognizer.velocity(in: recognizer.view) : moved
        guard
            let way = PhoneSwipe.way(
                of: CGVector(dx: movement.x, dy: movement.y), rightToLeft: pan.rightToLeft)
        else { return false }
        let finger = finger(way)
        guard pan.model.target(of: finger) != nil else { return false }
        self.finger = finger
        return true
    }

    /// Waits for a sideways scroll that was not found over the touched view (a table inside a web view).
    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer, shouldRequireFailureOf other: UIGestureRecognizer
    ) -> Bool {
        !startsAtEdge && other.scrollView?.scrollsSideways == true
    }

    /// The other scroll views wait until the direction is known, which is at the first movement.
    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer
    ) -> Bool {
        guard let scroll = other.scrollView else { return false }
        return startsAtEdge || !scroll.scrollsSideways
    }

    /// The rows of a list must not take the finger that moves the screens for a tap: whatever else follows the touch
    /// is cancelled. A note needs no such help, and its web view would lose more than the tap.
    func takeTouch(from recognizer: UIGestureRecognizer) {
        guard pan.model.rowScreens.contains(pan.model.front) else { return }
        for other in touch?.gestureRecognizers ?? [] where other !== recognizer && other.isEnabled {
            other.isEnabled = false
            other.isEnabled = true
        }
    }

    private func finger(_ way: PhoneFinger.Way) -> PhoneFinger {
        PhoneFinger(
            way, startsAtEdge: startsAtEdge, isOverSidewaysScroll: isOverSidewaysScroll,
            keyboardIsUp: pan.keyboardIsUp, textIsSelected: textIsSelected, isOverPushedScreen: isOverPushedScreen,
            hasRested: PhoneSwipe.hasRested(from: start, to: touch?.timestamp ?? start))
    }
}

extension UIGestureRecognizer {
    /// The scroll view that this recognizer scrolls.
    fileprivate var scrollView: UIScrollView? {
        guard let scroll = view as? UIScrollView, scroll.panGestureRecognizer === self else { return nil }
        return scroll
    }
}

extension UIScrollView {
    fileprivate var scrollsSideways: Bool {
        let insets = adjustedContentInset
        return isScrollEnabled && contentSize.width + insets.left + insets.right > bounds.width + 1
    }
}

extension UIResponder {
    /// The navigation controller the view is in.
    fileprivate var navigation: UINavigationController? {
        sequence(first: self, next: \.next).lazy.compactMap { $0 as? UINavigationController }.first
    }

    private static weak var reported: UIResponder?

    /// Whether the text that has the focus has a selection longer than the caret.
    fileprivate static var hasSelectedText: Bool {
        reported = nil
        UIApplication.shared.sendAction(#selector(reportFirstResponder), to: nil, from: nil, for: nil)
        return (reported as? any UITextInput)?.selectedTextRange?.isEmpty == false
    }

    @objc private func reportFirstResponder() { UIResponder.reported = self }
}

/// The note column comes to the front and leaves it. Going to the list loses nothing typed, and the bar of the phone says
/// the words and the state of saving of the note in front: beside the list the column is alive, but not in front.
struct NoteFrontChanges: ViewModifier {
    let session: VaultSession
    @State private var front = NoteFront()
    @Environment(\.isFrontPage) private var isFrontPage
    @Environment(\.phonePlace) private var phonePlace
    @Environment(PhoneNoteScreens.self) private var noteScreens: PhoneNoteScreens?

    func body(content: Content) -> some View {
        content
            .onAppear { if isFrontPage { front.came(in: phonePlace, of: noteScreens) } }
            .onDisappear { front.left(session.openNote, of: noteScreens) }
            .onChange(of: isFrontPage) { followPage() }
    }

    /// The keyboard goes first, which also finishes a word that is being composed or corrected, so it is in the text
    /// that is saved.
    private func followPage() {
        if isFrontPage {
            front.came(in: phonePlace, of: noteScreens)
        } else {
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            front.left(session.openNote, of: noteScreens)
        }
    }
}
