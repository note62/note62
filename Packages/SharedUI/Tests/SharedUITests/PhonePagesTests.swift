import CoreGraphics
import Testing

@testable import SharedUI

@MainActor
struct PhonePagesTests {
    /// A place at rest with everything to show.
    private func place(
        _ front: PhonePage = .list, hasContent: Bool = true, hasPanel: Bool = true
    ) -> PhonePagesModel {
        PhonePagesModel(front: front, hasContent: hasContent, hasPanel: hasPanel)
    }

    // MARK: Moves

    @Test func aFingerMovesByOneScreen() {
        let pages = place()
        for (way, page) in [
            (PhoneFinger.Way.onward, PhonePage.content), (.onward, .panel), (.back, .content), (.back, .list),
        ] {
            #expect(pages.beginFinger(PhoneFinger(way)))
            #expect(pages.uncovered == page)
            pages.endFinger(completes: true)
            #expect(pages.front == page)
            pages.arrived(pages.arrival)
        }
        #expect(pages.target(of: PhoneFinger(.back)) == nil)
        #expect(place(.panel).target(of: PhoneFinger(.onward)) == nil)
    }

    @Test func aFingerThatGivesUpLeavesTheScreenInFront() {
        let pages = place(.content)
        pages.beginFinger(PhoneFinger(.back))
        #expect(pages.front == .content)
        pages.endFinger(completes: false)
        #expect(pages.front == .content)
        #expect(pages.uncovered == nil)
        #expect(pages.isMoving)
        pages.arrived(pages.arrival)
        #expect(!pages.isMoving)
    }

    @Test func aCallNeverSkipsTheContent() {
        let pages = place()
        #expect(!pages.move(to: .panel))
        #expect(!pages.move(to: .list))
        #expect(pages.front == .list)
        #expect(pages.move(to: .content))
        #expect(pages.front == .content)
        #expect(!place(.panel).move(to: .list))
    }

    @Test func thereIsNoMoveToAnEmptyContent() {
        let pages = place(hasContent: false)
        #expect(pages.target(of: PhoneFinger(.onward)) == nil)
        #expect(!pages.move(to: .content))
        pages.hasContent = true
        #expect(pages.target(of: PhoneFinger(.onward)) == .content)
        #expect(pages.move(to: .content))
    }

    @Test func thereIsNoMoveToAMissingPanel() {
        let pages = place(.content, hasPanel: false)
        #expect(pages.target(of: PhoneFinger(.onward)) == nil)
        #expect(!pages.move(to: .panel))
        #expect(pages.target(of: PhoneFinger(.back)) == .list)
    }

    @Test func aPlaceStartsOnAScreenThatExists() {
        #expect(place(.panel, hasContent: false).front == .list)
        #expect(place(.panel, hasPanel: false).front == .content)
        #expect(place(.panel).front == .panel)
    }

    // MARK: What a screen loses

    @Test func aLostContentBringsTheList() {
        for front in [PhonePage.content, .panel] {
            let pages = place(front)
            pages.hasContent = false
            #expect(pages.front == .list)
            #expect(pages.isMoving)
        }
    }

    @Test func aLostPanelBringsTheContent() {
        let pages = place(.panel)
        pages.hasPanel = false
        #expect(pages.front == .content)
        let list = place()
        list.hasPanel = false
        #expect(!list.isMoving)
    }

    @Test func aContentLostUnderTheFingerReturnsTheList() {
        let pages = place()
        pages.beginFinger(PhoneFinger(.onward))
        pages.hasContent = false
        #expect(pages.uncovered == nil)
        #expect(pages.front == .list)
        let arrival = pages.arrival
        pages.endFinger(completes: true)
        #expect(pages.front == .list)
        #expect(pages.arrival == arrival)
    }

    @Test func aContentLostDuringItsArrivalReturnsTheList() {
        let pages = place()
        pages.move(to: .content)
        let first = pages.arrival
        pages.hasContent = false
        #expect(pages.front == .list)
        pages.arrived(first)
        #expect(pages.isMoving)
        pages.arrived(pages.arrival)
        #expect(!pages.isMoving)
    }

    // MARK: What stops a move

    @Test func theKeyboardAndASelectionStopOnlyAFinger() {
        let pages = place(.content)
        for way in PhoneFinger.Way.allCases {
            #expect(pages.target(of: PhoneFinger(way, startsAtEdge: true, keyboardIsUp: true)) == nil)
            #expect(pages.target(of: PhoneFinger(way, startsAtEdge: true, textIsSelected: true)) == nil)
        }
        #expect(pages.move(to: .list))
    }

    @Test func nothingMovesDuringATransition() {
        let pages = place(.content)
        pages.beginFinger(PhoneFinger(.onward))
        #expect(!pages.beginFinger(PhoneFinger(.back)))
        #expect(!pages.move(to: .list))
        pages.endFinger(completes: false)
        #expect(pages.target(of: PhoneFinger(.back)) == nil)
        #expect(!pages.move(to: .list))
        #expect(!pages.goBack { _ in Issue.record("nothing is pushed") })
        pages.arrived(pages.arrival)
        #expect(pages.move(to: .list))
    }

    @Test func aViewThatGoesAwayDoesNotBlockTheMoves() {
        let pages = place()
        pages.move(to: .content)
        pages.stopMoving()
        #expect(pages.front == .content)
        pages.beginFinger(PhoneFinger(.back))
        pages.stopMoving()
        #expect(pages.front == .content)
        #expect(pages.move(to: .panel))
    }

    // MARK: Back

    @Test func backLeavesAPushedScreenFirst() {
        let pages = place(.content)
        pages.pushed[.content] = 2
        var popped: [PhonePage] = []
        for left in [1, 0] {
            #expect(
                pages.goBack {
                    popped.append($0)
                    pages.pushed[$0] = left
                })
            #expect(pages.front == .content)
        }
        #expect(popped == [.content, .content])
        #expect(pages.goBack { popped.append($0) })
        #expect(pages.front == .list)
        pages.arrived(pages.arrival)
        #expect(!pages.canGoBack)
        #expect(!pages.goBack { popped.append($0) })
        #expect(popped.count == 2)
    }

    @Test func aFingerBackOverAPushedScreenBelongsToItsStack() {
        let pages = place(.content)
        pages.pushed[.content] = 1
        #expect(pages.target(of: PhoneFinger(.back)) == nil)
        #expect(pages.target(of: PhoneFinger(.back, startsAtEdge: true)) == nil)
        #expect(pages.target(of: PhoneFinger(.onward)) == .panel)
        pages.pushed = [.list: 1]
        #expect(pages.target(of: PhoneFinger(.back)) == .list)
    }

    // MARK: Sideways scrolling

    @Test func aSidewaysScrollWinsExceptFromTheEdge() {
        let pages = place(.content)
        for way in PhoneFinger.Way.allCases {
            #expect(pages.target(of: PhoneFinger(way, isOverSidewaysScroll: true)) == nil)
        }
        #expect(pages.target(of: PhoneFinger(.back, startsAtEdge: true, isOverSidewaysScroll: true)) == .list)
        #expect(pages.target(of: PhoneFinger(.onward, startsAtEdge: true, isOverSidewaysScroll: true)) == nil)
    }

    @Test func aBoardLetsOnlyTheEdgeGoBack() {
        let pages = place(.content)
        pages.onlyFromEdge = [.content]
        for way in PhoneFinger.Way.allCases { #expect(pages.target(of: PhoneFinger(way)) == nil) }
        #expect(pages.target(of: PhoneFinger(.back, startsAtEdge: true)) == .list)
        #expect(pages.target(of: PhoneFinger(.onward, startsAtEdge: true)) == nil)
        #expect(pages.move(to: .panel))
        pages.arrived(pages.arrival)
        #expect(pages.target(of: PhoneFinger(.back)) == .content)
    }

    // MARK: Numbers

    @Test func aVerticalMovementIsNotAMove() {
        #expect(PhoneSwipe.way(of: CGVector(dx: -12, dy: 3)) == .onward)
        #expect(PhoneSwipe.way(of: CGVector(dx: 12, dy: -3)) == .back)
        #expect(PhoneSwipe.way(of: CGVector(dx: 3, dy: 12)) == nil)
        #expect(PhoneSwipe.way(of: CGVector(dx: -10, dy: 10)) == nil)
        #expect(PhoneSwipe.way(of: CGVector(dx: 15, dy: 10)) == .back)
        #expect(PhoneSwipe.way(of: .zero) == nil)
    }

    @Test func rightToLeftTurnsTheDirectionAndTheEdge() {
        #expect(PhoneSwipe.way(of: CGVector(dx: 12, dy: 0), rightToLeft: true) == .onward)
        #expect(PhoneSwipe.way(of: CGVector(dx: -12, dy: 0), rightToLeft: true) == .back)
        #expect(PhoneSwipe.startsAtEdge(x: 380, width: 393, rightToLeft: true))
        #expect(!PhoneSwipe.startsAtEdge(x: 10, width: 393, rightToLeft: true))
        #expect(PhoneSwipe.startsAtEdge(x: 24, width: 393))
        #expect(!PhoneSwipe.startsAtEdge(x: 25, width: 393))
    }

    @Test(arguments: [
        // A slow finger has to get over the half.
        (190.0, 0.0, false), (197, 0, true),
        // A fast one needs less, a finger that turned back more.
        (40, 800, true), (40, 300, false), (250, -400, false), (300, -400, true),
        // Never against the move.
        (-5, 2000, false), (0, 2000, false),
    ])
    func distanceAndSpeedDecide(distance: Double, speed: Double, completes: Bool) {
        #expect(PhoneSwipe.completes(distance: distance, speed: speed, width: 393) == completes)
        #expect(!PhoneSwipe.completes(distance: distance, speed: speed, width: 0))
    }
}
