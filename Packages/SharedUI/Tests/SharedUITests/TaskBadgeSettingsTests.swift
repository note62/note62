import TasksKit
import Testing

@testable import SharedUI

@Suite struct TaskBadgeSettingsTests {
    @Test func bothSwitchesAreOnByDefault() {
        let scratch = TestDefaults("TaskBadgeSettingsTests")
        defer { scratch.cleanup() }
        #expect(TaskBadgeSettings.isDockEnabled(scratch.defaults))
        #expect(TaskBadgeSettings.isMenuBarEnabled(scratch.defaults))
    }

    @Test func eachSwitchLeavesTheOtherAlone() {
        let scratch = TestDefaults("TaskBadgeSettingsTests")
        defer { scratch.cleanup() }
        scratch.defaults.set(false, forKey: TaskBadgeSettings.dockKey)
        #expect(!TaskBadgeSettings.isDockEnabled(scratch.defaults))
        #expect(TaskBadgeSettings.isMenuBarEnabled(scratch.defaults))
        scratch.defaults.set(true, forKey: TaskBadgeSettings.dockKey)
        scratch.defaults.set(false, forKey: TaskBadgeSettings.menuBarKey)
        #expect(TaskBadgeSettings.isDockEnabled(scratch.defaults))
        #expect(!TaskBadgeSettings.isMenuBarEnabled(scratch.defaults))
    }

    @Test func dockOffMenuBarOnShowsTheMenuBarBadgeAfterApproval() {
        // Not asked yet: the policy asks although the Dock switch is off; the menu bar badge waits for the answer.
        #expect(
            DockBadgePolicy.actions(
                count: 3, authorization: .notRequested, alreadyAsked: false, enabled: false,
                menuBarWantsPermission: true) == [.requestAuthorization])
        #expect(MenuBarTaskBadge.make(today: 3, overdue: 0, authorization: .notRequested, enabled: true) == nil)
        // Approved: the Dock stays empty, the menu bar shows the number.
        #expect(
            DockBadgePolicy.actions(
                count: 3, authorization: .allowed, alreadyAsked: true, enabled: false,
                menuBarWantsPermission: true) == [.clear])
        #expect(
            MenuBarTaskBadge.make(today: 3, overdue: 0, authorization: .allowed, enabled: true)
                == MenuBarTaskBadge(count: 3, tone: .today))
    }

    @Test func theMenuBarSwitchHidesOnlyTheMenuBarBadge() {
        #expect(MenuBarTaskBadge.make(today: 2, overdue: 1, authorization: .allowed, enabled: false) == nil)
        #expect(
            MenuBarTaskBadge.make(today: 2, overdue: 1, authorization: .allowed, enabled: true)
                == MenuBarTaskBadge(count: 3, tone: .overdue))
    }
}
