import IntelligenceKit
import Testing

@testable import SharedUI

@Suite("Status line of the on-device model in the settings")
struct QuickActionTextOnDeviceStatusTests {
    @Test("An available model has no status line")
    func availableHasNoStatus() {
        #expect(QuickActionText.onDeviceStatus(.available) == nil)
    }

    @Test("Every reason gives its own text")
    func everyReasonHasText() {
        for reason in OnDeviceUnavailableReason.allCases {
            let text = QuickActionText.onDeviceStatus(.unavailable(reason))
            #expect(text == QuickActionText.reason(reason))
            #expect(text?.isEmpty == false)
        }
    }
}
