import CoreGraphics
import Foundation
import Observation

// The three screens of a place of the phone (docs/09, "Three screens"): which one is in front, which moves are
// allowed and what back means. This is the logic; `PhonePagesView` of the iOS app draws it and asks it.

/// The screens from the leading edge to the trailing one.
public enum PhonePage: Int, CaseIterable, Sendable {
    case list
    case content
    case panel

    public var next: PhonePage? { PhonePage(rawValue: rawValue + 1) }
    public var previous: PhonePage? { PhonePage(rawValue: rawValue - 1) }
}

/// A finger that would change the screen, and what is true at that moment.
public struct PhoneFinger: Equatable, Sendable {
    public enum Way: CaseIterable, Sendable {
        /// Towards the leading edge: to the next screen.
        case onward
        /// Towards the trailing edge: to the previous one.
        case back
    }

    public var way: Way
    /// It started at the leading edge of the screen.
    public var startsAtEdge: Bool
    /// Something under it scrolls sideways: a wide table, code, a board.
    public var isOverSidewaysScroll: Bool
    public var keyboardIsUp: Bool
    public var textIsSelected: Bool
    /// It is over a screen pushed inside the one in front.
    public var isOverPushedScreen: Bool
    /// It lay still before it moved (``PhoneSwipe/hasRested(from:to:)``).
    public var hasRested: Bool

    public init(
        _ way: Way, startsAtEdge: Bool = false, isOverSidewaysScroll: Bool = false, keyboardIsUp: Bool = false,
        textIsSelected: Bool = false, isOverPushedScreen: Bool = false, hasRested: Bool = false
    ) {
        self.way = way
        self.startsAtEdge = startsAtEdge
        self.isOverSidewaysScroll = isOverSidewaysScroll
        self.keyboardIsUp = keyboardIsUp
        self.textIsSelected = textIsSelected
        self.isOverPushedScreen = isOverPushedScreen
        self.hasRested = hasRested
    }
}

/// The numbers of the gesture.
public enum PhoneSwipe {
    /// How far from the leading edge a finger still starts at it.
    public static let edgeWidth: CGFloat = 24
    /// How many times more sideways than up or down a finger has to go; less is a vertical scroll.
    static let slope: CGFloat = 1.5
    /// The time for which the speed of a lifted finger still counts, in seconds.
    static let glide: CGFloat = 0.2
    /// The seconds after which a finger that did not move yet is a long press.
    static let rest: TimeInterval = 0.4

    /// Whether a finger that began to move only now belongs to a long press: a menu or a drag of a row, a selection of
    /// text. Both times are those of the touch.
    public static func hasRested(from start: TimeInterval, to movement: TimeInterval) -> Bool {
        movement - start >= rest
    }

    /// Where a movement goes; nil when it is rather vertical.
    public static func way(of movement: CGVector, rightToLeft: Bool = false) -> PhoneFinger.Way? {
        guard movement.dx != 0, abs(movement.dx) >= slope * abs(movement.dy) else { return nil }
        return (movement.dx < 0) != rightToLeft ? .onward : .back
    }

    public static func startsAtEdge(x: CGFloat, width: CGFloat, rightToLeft: Bool = false) -> Bool {
        (rightToLeft ? width - x : x) <= edgeWidth
    }

    /// Whether a lifted finger changes the screen: with its speed it would get over the half. `distance` (points) and
    /// `speed` (points per second) are positive in the direction of the move.
    public static func completes(distance: CGFloat, speed: CGFloat, width: CGFloat) -> Bool {
        width > 0 && distance > 0 && distance + speed * glide >= width / 2
    }
}

/// The state of the three screens of one place. The place says what it has; the moves are decided here.
@MainActor
@Observable
public final class PhonePagesModel {
    /// The screen in front. It changes when a move is decided, before the screens arrive.
    public private(set) var front: PhonePage
    /// The screen that the finger is uncovering.
    public private(set) var uncovered: PhonePage?
    /// Changes with every move that the view has to animate; give it to `arrived`.
    public private(set) var arrival = 0
    public private(set) var isArriving = false
    /// Whether the last `arrival` slides; a change of the place is at its screen at once.
    public private(set) var isAnimated = true

    /// Whether the content has something to show. The content and the panel give way to the list without it.
    public var hasContent: Bool { didSet { leaveMissing() } }
    public var hasPanel: Bool { didSet { leaveMissing() } }
    /// How many screens each one has pushed in its own stack.
    public var pushed: [PhonePage: Int] = [:]
    /// The screens that only a finger from the leading edge changes, for example a board.
    public var onlyFromEdge: Set<PhonePage> = []
    /// The screens made of rows: a finger that moves them must not count as a tap on a row, so the other gestures of its
    /// touch are cancelled. Over a note they are not, its web view would lose more than the tap.
    public var rowScreens: Set<PhonePage> = [.list]
    /// What needs the finger for itself: the selection of several notes, a drag in the tree.
    public var holds: Set<Hold> = []

    public enum Hold: Sendable { case selection, drag }

    public init(front: PhonePage = .list, hasContent: Bool = false, hasPanel: Bool = false) {
        self.hasContent = hasContent
        self.hasPanel = hasPanel
        self.front = front
        self.front = nearest(to: front)
    }

    /// A finger or an animation is moving the screens.
    public var isMoving: Bool { uncovered != nil || isArriving }

    public var canGoBack: Bool { !isMoving && (hasPushed(front) || front.previous != nil) }

    /// A move by a button or by the app: to a neighbor that has something to show. The keyboard and a selected text
    /// stop only a finger, otherwise a result of a search or the back button would do nothing.
    public func canMove(to page: PhonePage) -> Bool {
        !isMoving && abs(page.rawValue - front.rawValue) == 1 && exists(page)
    }

    /// False when the move is not allowed and nothing happened.
    @discardableResult
    public func move(to page: PhonePage) -> Bool {
        guard canMove(to: page) else { return false }
        bring(page)
        return true
    }

    /// Brings a screen that the app asks for (an opened note, a tap in the bottom bar), whatever is moving and however
    /// far it is. False when there is nothing to show.
    @discardableResult
    public func show(_ page: PhonePage, animated: Bool) -> Bool {
        guard exists(page) else { return false }
        if page != front || uncovered != nil { bring(page, animated: animated) }
        return true
    }

    /// Back by a button or by the escape of VoiceOver: first a pushed screen (the place removes it in `pop`), then
    /// the screen before this one.
    @discardableResult
    public func goBack(pop: (PhonePage) -> Void) -> Bool {
        guard canGoBack else { return false }
        if hasPushed(front) {
            pop(front)
            return true
        }
        return front.previous.map { move(to: $0) } ?? false
    }

    /// The screen that a finger would bring; nil when it belongs to something else.
    public func target(of finger: PhoneFinger) -> PhonePage? {
        guard holds.isEmpty, !finger.keyboardIsUp, !finger.textIsSelected, !finger.hasRested else { return nil }
        let isEdgeBack = finger.startsAtEdge && finger.way == .back
        if finger.isOverSidewaysScroll || onlyFromEdge.contains(front), !isEdgeBack { return nil }
        // The navigation controller goes back over a pushed screen itself.
        if finger.way == .back, finger.isOverPushedScreen || hasPushed(front) { return nil }
        guard let page = finger.way == .onward ? front.next : front.previous, canMove(to: page) else { return nil }
        return page
    }

    @discardableResult
    public func beginFinger(_ finger: PhoneFinger) -> Bool {
        guard let page = target(of: finger) else { return false }
        uncovered = page
        return true
    }

    /// The finger was lifted: the uncovered screen comes to the front, or the one in front returns.
    public func endFinger(completes: Bool) {
        guard let page = uncovered else { return }
        bring(completes ? page : front)
    }

    /// The animation of an `arrival` ended; an older one says nothing about a newer move.
    public func arrived(_ arrival: Int) {
        if arrival == self.arrival { isArriving = false }
    }

    /// The view is not on screen to end the move.
    public func stopMoving() {
        uncovered = nil
        isArriving = false
    }

    private func hasPushed(_ page: PhonePage) -> Bool { (pushed[page] ?? 0) > 0 }

    private func exists(_ page: PhonePage) -> Bool {
        switch page {
        case .list: true
        case .content: hasContent
        case .panel: hasContent && hasPanel
        }
    }

    private func nearest(to page: PhonePage) -> PhonePage {
        if exists(page) { return page }
        return hasContent ? .content : .list
    }

    private func bring(_ page: PhonePage, animated: Bool = true) {
        uncovered = nil
        isAnimated = animated
        front = page
        arrival += 1
        isArriving = true
    }

    /// The screen in front or the one under the finger has nothing to show any more. This does not wait for a move.
    private func leaveMissing() {
        if !exists(front) || uncovered.map({ !exists($0) }) == true { bring(nearest(to: front)) }
    }
}
