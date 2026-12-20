import CoreGraphics
import Testing

@testable import SharedUI

@Suite struct AgentHistorySizeTests {
    @Test func defaultIsMuchLargerThanTheOldBubble() {
        let size = AgentHistorySize.clamped(AgentHistorySize.defaultSize)
        #expect(size.width > 320 && size.height >= 8 * 38 + 32)
    }

    @Test func limitsHoldBothWays() {
        #expect(AgentHistorySize.clamped(CGSize(width: 10, height: 10)) == CGSize(width: 320, height: 240))
        #expect(AgentHistorySize.clamped(CGSize(width: 5000, height: 5000)) == CGSize(width: 900, height: 900))
    }

    @Test func smallWindowCapsTheMaximumButNotBelowTheMinimum() {
        let capped = AgentHistorySize.clamped(
            CGSize(width: 900, height: 900), windowSize: CGSize(width: 700, height: 600))
        #expect(capped == CGSize(width: 620, height: 520))
        let tiny = AgentHistorySize.clamped(
            CGSize(width: 900, height: 900), windowSize: CGSize(width: 100, height: 100))
        #expect(tiny == CGSize(width: 320, height: 240))
    }

    @Test func nonFiniteFallsBackToDefault() {
        #expect(AgentHistorySize.clamped(CGSize(width: CGFloat.nan, height: 400)) == AgentHistorySize.defaultSize)
    }

    @Test func dragAddsTranslationAndClamps() {
        let start = CGSize(width: 460, height: 460)
        #expect(
            AgentHistorySize.resized(from: start, translation: CGSize(width: 40, height: -60))
                == CGSize(width: 500, height: 400))
        #expect(
            AgentHistorySize.resized(from: start, translation: CGSize(width: -999, height: 999))
                == CGSize(width: 320, height: 900))
    }

    @Test func storeReturnsDefaultThenSavedSize() {
        let defaults = TestDefaults()
        let store = AgentHistorySizeStore(defaults: defaults.defaults)
        #expect(store.load() == AgentHistorySize.defaultSize)
        store.save(CGSize(width: 600, height: 500))
        #expect(AgentHistorySizeStore(defaults: defaults.defaults).load() == CGSize(width: 600, height: 500))
    }

    @Test func storeClampsOnSaveAndLoad() {
        let defaults = TestDefaults()
        let store = AgentHistorySizeStore(defaults: defaults.defaults)
        store.save(CGSize(width: 5000, height: 1))
        #expect(store.load() == CGSize(width: 900, height: 240))
        store.save(CGSize(width: 900, height: 900))
        #expect(store.load(windowSize: CGSize(width: 700, height: 600)) == CGSize(width: 620, height: 520))
    }
}
