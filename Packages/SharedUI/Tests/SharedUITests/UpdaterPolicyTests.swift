import Testing

@testable import SharedUI

@Suite struct UpdaterPolicyTests {
    @Test func enabledOnlyInDirectBuildWithKey() {
        #expect(UpdaterPolicy.isEnabled(isDirectBuild: true, publicEDKey: "abc123="))
        #expect(!UpdaterPolicy.isEnabled(isDirectBuild: false, publicEDKey: "abc123="))
    }

    @Test func disabledWithoutKey() {
        #expect(!UpdaterPolicy.isEnabled(isDirectBuild: true, publicEDKey: nil))
        #expect(!UpdaterPolicy.isEnabled(isDirectBuild: true, publicEDKey: ""))
        #expect(!UpdaterPolicy.isEnabled(isDirectBuild: true, publicEDKey: "  \n"))
    }

    @Test func disabledWithUnexpandedBuildSetting() {
        #expect(!UpdaterPolicy.isEnabled(isDirectBuild: true, publicEDKey: "$(SPARKLE_PUBLIC_ED_KEY)"))
    }

    @Test func feedURLMustBeHTTPS() {
        #expect(UpdaterPolicy.isValidFeedURL("https://github.com/note62/note62/releases/latest/download/appcast.xml"))
        #expect(!UpdaterPolicy.isValidFeedURL("http://example.com/appcast.xml"))
        #expect(!UpdaterPolicy.isValidFeedURL("file:///tmp/appcast.xml"))
        #expect(!UpdaterPolicy.isValidFeedURL("https://"))
        #expect(!UpdaterPolicy.isValidFeedURL(""))
        #expect(!UpdaterPolicy.isValidFeedURL(nil))
    }
}
