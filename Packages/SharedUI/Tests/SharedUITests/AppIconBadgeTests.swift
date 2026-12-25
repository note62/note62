import Foundation
import TasksKit
import Testing
import VaultKit

@testable import SharedUI

@MainActor
private final class FakeBadgeCenter: AppBadgeCenter {
    var status = BadgeAuthorization.allowed
    var statusWhenAsked = BadgeAuthorization.allowed
    var asked = 0
    var badges: [Int] = []
    var scheduled: [TaskBadgeDay] = []
    var others = 0

    func authorization() async -> BadgeAuthorization { status }

    func requestAuthorization() async {
        asked += 1
        status = statusWhenAsked
    }

    func setBadge(_ count: Int) async { badges.append(count) }
    func otherPendingCount() async -> Int { others }
    func replaceScheduled(_ days: [TaskBadgeDay]) async { scheduled = days }
}

private let prague = TimeZone(identifier: "Europe/Prague")!

/// Today is 11 December 2026 at 09:00.
private let morning: Date = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = prague
    return calendar.date(from: DateComponents(year: 2026, month: 12, day: 11, hour: 9))!
}()

private let tasks = """
    - [ ] late @2026-12-01
    - [ ] today @2026-12-11 23:00
    - [@] going @2026-12-11
    - [x] done @2026-12-11
    - [-] cancelled @2026-12-11
    - [~] deferred @2026-12-11
    - [ ] no date
    - [ ] tomorrow @2026-12-12
    - [ ] next week @2026-12-18
    - [~] deferred later @2026-12-12
    """

private func day(_ number: Int, _ count: Int) -> TaskBadgeDay {
    TaskBadgeDay(date: TaskDate(year: 2026, month: 12, day: number)!, count: count)
}

@MainActor
@Suite struct AppIconBadgeTests {
    @MainActor
    private struct Setup {
        let folder: TempFolder
        let session: VaultSession
        let center = FakeBadgeCenter()
        let scratch = TestDefaults("AppIconBadgeTests")
        let badge: AppIconBadge

        init(_ text: String) async throws {
            folder = try TempFolder()
            try folder.write("A.md", text)
            session = try await makeIndexedSession(folder)
            badge = AppIconBadge(center: center, defaults: scratch.defaults, now: { morning }, timeZone: { prague })
        }
    }

    @Test func theNumberAndThePlanForTheComingDays() async throws {
        let setup = try await Setup(tasks)
        defer { setup.session.stop() }
        await setup.badge.update(session: setup.session)
        #expect(setup.center.badges == [3])
        #expect(setup.center.scheduled == [day(12, 4), day(18, 5)])
        #expect(setup.center.asked == 0)
    }

    @Test func thePlanLeavesRoomForTheReminders() async throws {
        let setup = try await Setup(tasks)
        defer { setup.session.stop() }
        setup.center.others = 63
        await setup.badge.update(session: setup.session)
        #expect(setup.center.scheduled == [day(12, 4)])
    }

    @Test func theSwitchRemovesTheBadgeAndThePlan() async throws {
        let setup = try await Setup(tasks)
        defer { setup.session.stop() }
        await setup.badge.update(session: setup.session)
        setup.scratch.defaults.set(false, forKey: TaskBadgeSettings.appIconKey)
        await setup.badge.update(session: setup.session)
        #expect(setup.center.badges == [3, 0])
        #expect(setup.center.scheduled.isEmpty)
        setup.scratch.defaults.set(true, forKey: TaskBadgeSettings.appIconKey)
        await setup.badge.update(session: setup.session)
        #expect(setup.center.badges == [3, 0, 3])
    }

    @Test func withoutAVaultTheBadgeGoesAway() async throws {
        let setup = try await Setup(tasks)
        defer { setup.session.stop() }
        await setup.badge.update(session: setup.session)
        await setup.badge.update(session: nil)
        #expect(setup.center.badges == [3, 0])
        #expect(setup.center.scheduled.isEmpty)
    }

    @Test func thePermissionIsAskedForOnceAndOnlyInFront() async throws {
        let setup = try await Setup(tasks)
        defer { setup.session.stop() }
        setup.center.status = .notRequested
        setup.center.statusWhenAsked = .notRequested
        setup.badge.mayAskPermission = { false }
        await setup.badge.update(session: setup.session)
        #expect(setup.center.asked == 0)
        setup.badge.mayAskPermission = { true }
        await setup.badge.update(session: setup.session)
        await setup.badge.update(session: setup.session)
        #expect(setup.center.asked == 1)
        #expect(setup.center.badges.isEmpty)
    }

    @Test func aTaskOfAComingDayIsAReasonToAsk() async throws {
        let setup = try await Setup("- [ ] tomorrow @2026-12-12\n")
        defer { setup.session.stop() }
        setup.center.status = .notRequested
        await setup.badge.update(session: setup.session)
        #expect(setup.center.asked == 1)
        #expect(setup.center.badges == [0])
        #expect(setup.center.scheduled == [day(12, 1)])
    }

    @Test func aRefusedBadgeIsLeftAlone() async throws {
        let setup = try await Setup(tasks)
        defer { setup.session.stop() }
        setup.center.status = .denied
        await setup.badge.update(session: setup.session)
        #expect(setup.badge.authorization == .denied)
        #expect(setup.center.badges.isEmpty)
        #expect(setup.center.scheduled.isEmpty)
        #expect(setup.center.asked == 0)
    }

    @Test func aChangeWithoutAWindowCountsOnlyForTheFollowedVault() async throws {
        let setup = try await Setup(tasks)
        let other = try await Setup("- [ ] one @2026-12-11\n")
        defer {
            setup.session.stop()
            other.session.stop()
        }
        await setup.badge.update(session: setup.session)
        await setup.badge.updateInBackground(session: other.session)
        #expect(setup.center.badges == [3])
        await setup.badge.updateInBackground(session: setup.session)
        #expect(setup.center.badges == [3, 3])
    }

    @Test func aClosedVaultStaysWithoutABadge() async throws {
        let setup = try await Setup(tasks)
        defer { setup.session.stop() }
        await setup.badge.update(session: setup.session)
        await setup.badge.update(session: nil)
        await setup.badge.updateInBackground(session: setup.session)
        #expect(setup.center.badges == [3, 0])
        #expect(setup.center.scheduled.isEmpty)
    }

    @Test func theSwitchClearsAlsoWhenTheIndexCannotBeRead() async throws {
        let setup = try await Setup(tasks)
        defer { setup.session.stop() }
        await setup.badge.update(session: setup.session)
        setup.session.indexState = .failed("the index cannot be opened")
        setup.scratch.defaults.set(false, forKey: TaskBadgeSettings.appIconKey)
        await setup.badge.update(session: setup.session)
        #expect(setup.center.badges == [3, 0])
        #expect(setup.center.scheduled.isEmpty)
    }

    // MARK: The Dock of the Mac

    @Test func theDockPlansTheComingDaysUnderItsOwnSwitch() async throws {
        let setup = try await Setup(tasks)
        defer { setup.session.stop() }
        let dock = AppIconBadge.scheduleForDock(
            center: setup.center, defaults: setup.scratch.defaults, now: { morning }, timeZone: { prague })
        // The switch of iPhone and iPad says nothing about the Dock.
        setup.scratch.defaults.set(false, forKey: TaskBadgeSettings.appIconKey)
        await dock.update(session: setup.session)
        #expect(setup.center.scheduled == [day(12, 4), day(18, 5)])
        setup.scratch.defaults.set(false, forKey: TaskBadgeSettings.dockKey)
        await dock.update(session: setup.session)
        #expect(setup.center.scheduled.isEmpty)
    }

    @Test func theDockPlanNeverAsksForThePermission() async throws {
        let setup = try await Setup(tasks)
        defer { setup.session.stop() }
        let dock = AppIconBadge.scheduleForDock(
            center: setup.center, defaults: setup.scratch.defaults, now: { morning }, timeZone: { prague })
        setup.center.status = .notRequested
        await dock.update(session: setup.session)
        #expect(setup.center.asked == 0)
        #expect(setup.center.scheduled.isEmpty)
    }

    @Test func theDockPlanFollowsTheVaultAndGoesWithIt() async throws {
        let setup = try await Setup(tasks)
        let other = try await Setup("- [ ] one @2026-12-13\n")
        defer {
            setup.session.stop()
            other.session.stop()
        }
        let dock = AppIconBadge.scheduleForDock(
            center: setup.center, defaults: setup.scratch.defaults, now: { morning }, timeZone: { prague })
        await dock.update(session: setup.session)
        await dock.update(session: other.session)
        #expect(setup.center.scheduled == [day(13, 1)])
        await dock.update(session: nil)
        #expect(setup.center.scheduled.isEmpty)
    }

    @Test func theScheduledNumbersAndTheRemindersHaveIdentifiersOfTheirOwn() {
        let badge = UserNotificationsCenter.badgeIdentifierPrefix
        let reminder = UserNotificationsCenter.identifierPrefix
        #expect(!badge.hasPrefix(reminder) && !reminder.hasPrefix(badge))
    }
}
