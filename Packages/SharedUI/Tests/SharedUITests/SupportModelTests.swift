#if os(macOS)
import Foundation
import Testing
import ThemeKit

@testable import SharedUI

/// When the Mac app reminds that the development can be supported and what the choices do (docs/23, #1051).
@MainActor
@Suite struct SupportModelTests {
    /// One Mac: its own preferences, a clock that the test moves and the pages it was asked to open.
    @MainActor
    private final class Mac {
        static let start = Date(timeIntervalSince1970: 1_800_000_000)

        let scratch = TestDefaults("SupportModelTests")
        let synced: SupportPreferenceStore?
        var now = Mac.start
        var opens = true
        var opened: [URL] = []
        var offered: [URL] = []
        /// Whether the reminders were already turned off in the stored preferences when the page was opened.
        var wasOffWhenOpened: Bool?
        private(set) var model: SupportModel!

        init(synced: SupportPreferenceStore? = nil, stored: [String: Any] = [:]) {
            self.synced = synced
            for (key, value) in stored { scratch.defaults.set(value, forKey: key) }
            restart()
        }

        /// The app is started again with what is stored.
        func restart() {
            model = SupportModel(
                local: scratch.defaults, synced: synced, now: { [unowned self] in now },
                open: { [unowned self] url in
                    opened.append(url)
                    wasOffWhenOpened = value(SupportKey.remindersDisabled) as? Bool
                    return opens
                },
                offerLink: { [unowned self] in offered.append($0) })
            model.noteLaunch()
            model.promptIfDue()
        }

        func value(_ key: String) -> Any? { scratch.defaults.object(forKey: key) }

        func wait(days: Double) { now += days * 86_400 }

        /// The Mac after the first 30 days, with the badge shown.
        static func prompting(synced: SupportPreferenceStore? = nil) -> Mac {
            let mac = Mac(synced: synced)
            mac.wait(days: 30)
            mac.restart()
            return mac
        }
    }

    @Test func theFirstReminderComesThirtyDaysAfterTheFirstLaunch() {
        let mac = Mac()
        #expect(!mac.model.isPrompting)
        #expect(mac.value(SupportKey.firstLaunchAt) as? Date == Mac.start)
        mac.wait(days: 29.9)
        mac.restart()
        #expect(!mac.model.isPrompting)
        #expect(mac.value(SupportKey.firstLaunchAt) as? Date == Mac.start, "a later start keeps the date")
        mac.wait(days: 0.1)
        mac.restart()
        #expect(mac.model.isPrompting)
    }

    @Test func anAppThatRunsForWeeksShowsTheReminderWithoutARestart() {
        let mac = Mac()
        mac.wait(days: 31)
        mac.model.promptIfDue()
        #expect(mac.model.isPrompting)
    }

    @Test func aReminderNobodyAnsweredReturnsAfterNinetyDays() {
        let mac = Mac.prompting()
        mac.model.promptIfDue()
        #expect(mac.model.isPrompting, "it stays until the app quits")
        mac.wait(days: 89)
        mac.restart()
        #expect(!mac.model.isPrompting)
        mac.wait(days: 1)
        mac.restart()
        #expect(mac.model.isPrompting)
    }

    @Test func laterPostponesByNinetyDaysFromTheChoice() {
        let mac = Mac.prompting()
        mac.wait(days: 5)
        mac.model.later()
        #expect(!mac.model.isPrompting)
        #expect(mac.model.remindersEnabled)
        mac.wait(days: 89.9)
        mac.restart()
        #expect(!mac.model.isPrompting)
        mac.wait(days: 0.1)
        mac.restart()
        #expect(mac.model.isPrompting)
    }

    @Test func supportingTurnsTheRemindersOffBeforeThePageOpens() {
        let mac = Mac.prompting()
        mac.model.support()
        #expect(mac.wasOffWhenOpened == true)
        #expect(mac.opened == [SupportModel.pageURL])
        #expect(mac.offered.isEmpty)
        #expect(mac.model.isThanking)
        // The popover closes after the choice: that is not "Later".
        mac.model.later()
        mac.wait(days: 1000)
        mac.restart()
        #expect(!mac.model.isPrompting)
        #expect(!mac.model.remindersEnabled)
    }

    @Test func theAddressOfThePageCarriesNoIdentifier() {
        #expect(SupportModel.pageURL.absoluteString == "https://note62.com/support/")
    }

    @Test func aPageThatDoesNotOpenOffersItsLinkAndTheRemindersStayOff() {
        let mac = Mac.prompting()
        mac.opens = false
        mac.model.support()
        #expect(mac.offered == [SupportModel.pageURL])
        #expect(!mac.model.isPrompting)
        #expect(!mac.model.remindersEnabled)
        #expect(!mac.model.isThanking)
    }

    @Test func dontShowAgainIsPermanentAndOpensNothing() {
        let mac = Mac.prompting()
        mac.model.setReminders(false)
        #expect(!mac.model.isPrompting)
        #expect(mac.opened.isEmpty)
        #expect(!mac.model.isThanking)
        mac.wait(days: 1000)
        mac.restart()
        #expect(!mac.model.isPrompting)
    }

    @Test func onlyTheChoiceInSettingsTurnsTheRemindersOnAgain() {
        let mac = Mac.prompting()
        mac.model.setReminders(false)
        mac.model.setReminders(true)
        #expect(mac.model.remindersEnabled)
        // Still 90 days from the last time it was shown.
        #expect(mac.model.nextPossibleReminder == Mac.start + 120 * 86_400)
        mac.model.promptIfDue()
        #expect(!mac.model.isPrompting)
        mac.wait(days: 90)
        mac.restart()
        #expect(mac.model.isPrompting)
    }

    @Test func theDefaultIsNeverStored() {
        let mac = Mac.prompting()
        mac.model.later()
        #expect(mac.value(SupportKey.remindersDisabled) == nil)
    }

    @Test(arguments: [SupportKey.firstLaunchAt, SupportKey.remindersDisabled, SupportKey.nextReminderDate])
    func preferencesThatCannotBeReadHideTheReminder(_ key: String) {
        var stored: [String: Any] = [SupportKey.firstLaunchAt: Mac.start - 400 * 86_400]
        stored[key] = "damaged"
        let mac = Mac(stored: stored)
        #expect(!mac.model.isPrompting)
        #expect(!mac.model.remindersEnabled)
        #expect(mac.value(key) as? String == "damaged", "a start does not overwrite it")
        // The choice in Settings starts over.
        mac.model.setReminders(true)
        #expect(mac.model.remindersEnabled)
        mac.wait(days: 30)
        mac.restart()
        #expect(mac.model.isPrompting)
    }

    @Test func turningOffWorksWithDamagedPreferences() {
        let mac = Mac(stored: [SupportKey.nextReminderDate: "damaged"])
        mac.model.setReminders(false)
        #expect(mac.value(SupportKey.remindersDisabled) as? Bool == true)
    }

    @Test func theLabelOfTheBadgeReadsOnTheRed() {
        #expect(Contrast.ratio(SupportBadgeColors.text, SupportBadgeColors.fill) >= Contrast.aaNormalText)
    }

    // MARK: - Two Macs (a synchronized store; the app has none without the iCloud entitlement)

    @Test func turningOffOnOneMacHidesTheReminderOnTheOther() {
        let cloud = TestDefaults("cloud").defaults
        let first = Mac(synced: cloud)
        let second = Mac(synced: cloud)
        second.wait(days: 30)
        second.model.promptIfDue()
        #expect(second.model.isPrompting)
        first.model.setReminders(false)
        // The change arrives late, while the badge is shown.
        second.model.promptIfDue()
        #expect(!second.model.isPrompting)
        #expect(!second.model.remindersEnabled)
    }

    @Test func turnedOffWinsOverTurnedOnAndTheLaterDateWins() {
        let cloud = TestDefaults("cloud").defaults
        let mac = Mac.prompting(synced: cloud)
        cloud.set(Mac.start + 200 * 86_400, forKey: SupportKey.nextReminderDate)
        mac.model.later()
        #expect(cloud.object(forKey: SupportKey.nextReminderDate) as? Date == Mac.start + 200 * 86_400)
        mac.model.setReminders(false)
        // Another Mac turned the reminders on; this one was turned off here.
        cloud.set(false, forKey: SupportKey.remindersDisabled)
        mac.wait(days: 1000)
        mac.restart()
        #expect(!mac.model.isPrompting)
    }

    @Test func theFirstLaunchBelongsToOneMac() {
        let cloud = TestDefaults("cloud").defaults
        _ = Mac(synced: cloud)
        #expect(cloud.object(forKey: SupportKey.firstLaunchAt) == nil)
    }
}
#endif
