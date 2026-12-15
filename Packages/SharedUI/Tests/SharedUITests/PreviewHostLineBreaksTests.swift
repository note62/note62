import PreviewKit
import Testing

@testable import SharedUI

/// The "strict line breaks" setting reaches the page environment, also when it is set before the web view exists.
@MainActor
@Suite struct PreviewHostLineBreaksTests {
    @Test func settingIsKeptUntilTheControllerExistsAndFollowedAfterwards() {
        let host = PreviewHost()
        host.strictLineBreaks = true
        #expect(host.controller.environment.strictLineBreaks)
        host.strictLineBreaks = false
        #expect(!host.controller.environment.strictLineBreaks)
    }

    @Test func defaultIsOff() {
        #expect(!PreviewHost().controller.environment.strictLineBreaks)
    }
}
