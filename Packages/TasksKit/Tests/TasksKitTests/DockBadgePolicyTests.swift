import Testing

@testable import TasksKit

@Suite struct DockBadgePolicyTests {
    private func actions(_ count: Int, _ authorization: BadgeAuthorization, asked: Bool = false) -> [DockBadgeAction] {
        DockBadgePolicy.actions(count: count, authorization: authorization, alreadyAsked: asked)
    }

    @Test func theSwitchOffClearsAndNeverAsks() {
        for authorization in [BadgeAuthorization.notRequested, .allowed, .denied] {
            for asked in [false, true] {
                #expect(
                    DockBadgePolicy.actions(
                        count: 5, authorization: authorization, alreadyAsked: asked, enabled: false) == [.clear])
            }
        }
    }

    @Test func theSwitchOnBehavesAsBefore() {
        #expect(
            DockBadgePolicy.actions(count: 5, authorization: .allowed, alreadyAsked: true, enabled: true)
                == [.set(5)])
    }

    @Test func zeroClearsAndNeverAsks() {
        #expect(actions(0, .notRequested) == [.clear])
        #expect(actions(0, .allowed) == [.clear])
        #expect(actions(0, .denied) == [.clear])
    }

    @Test func firstNonZeroCountAsksForThePermission() {
        #expect(actions(3, .notRequested) == [.requestAuthorization])
    }

    @Test func itDoesNotAskTwice() {
        #expect(actions(3, .notRequested, asked: true) == [])
    }

    @Test func allowedShowsTheCount() {
        #expect(actions(7, .allowed) == [.set(7)])
        #expect(actions(7, .allowed, asked: true) == [.set(7)])
    }

    @Test func deniedIsRespected() {
        #expect(actions(7, .denied) == [])
        #expect(actions(7, .denied, asked: true) == [])
    }
}
