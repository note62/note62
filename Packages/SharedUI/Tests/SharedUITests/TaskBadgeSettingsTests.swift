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

    @Test func theMenuBarSwitchHidesOnlyTheMenuBarBadge() {
        #expect(MenuBarTaskBadge.make(today: 2, overdue: 1, authorization: .allowed, enabled: false) == nil)
        #expect(
            MenuBarTaskBadge.make(today: 2, overdue: 1, authorization: .allowed, enabled: true)
                == MenuBarTaskBadge(count: 3, tone: .overdue))
    }
}
