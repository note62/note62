import Testing

@testable import SharedUI

@Suite struct AboutInfoTests {
    @Test func versionWithBuild() {
        let info = AboutInfo(version: "0.1.0", build: "42", copyright: "© 2026 Note62")
        #expect(info.versionLine == "Version 0.1.0 (42)")
        #expect(info.reportText == "Note62 0.1.0 (42)")
    }

    @Test func buildEqualToVersionIsShownOnce() {
        let info = AboutInfo(version: "1.0", build: "1.0", copyright: nil)
        #expect(info.versionLine == "Version 1.0")
        #expect(info.reportText == "Note62 1.0")
    }

    @Test func missingParts() {
        #expect(AboutInfo(version: "2.0", build: nil, copyright: nil).versionLine == "Version 2.0")
        #expect(AboutInfo(version: " ", build: "7", copyright: nil).versionLine == "Build 7")
        #expect(AboutInfo(version: nil, build: "7", copyright: nil).reportText == "Note62 (7)")
        #expect(AboutInfo(version: nil, build: nil, copyright: nil).versionLine == "Version unknown")
        #expect(AboutInfo(version: nil, build: nil, copyright: nil).reportText == "Note62")
    }

    @Test func unexpandedBuildSettingIsIgnored() {
        let info = AboutInfo(version: "$(MARKETING_VERSION)", build: "3", copyright: "$(COPYRIGHT)")
        #expect(info.version == nil)
        #expect(info.copyright == AboutInfo.fallbackCopyright)
    }

    @Test func fallbackCopyrightNamesTheAuthor() {
        #expect(AboutInfo.fallbackCopyright == "Copyright © 2026 Jiří Václavovič")
        #expect(AboutInfo(version: nil, build: nil, copyright: nil).copyright == AboutInfo.fallbackCopyright)
    }

    @Test func readsInfoDictionary() {
        let info = AboutInfo(infoDictionary: [
            "CFBundleShortVersionString": "0.1.0", "CFBundleVersion": "42", "NSHumanReadableCopyright": "© 2026 Test",
        ])
        #expect(info == AboutInfo(version: "0.1.0", build: "42", copyright: "© 2026 Test"))
        #expect(AboutInfo(infoDictionary: nil).copyright == AboutInfo.fallbackCopyright)
    }
}
