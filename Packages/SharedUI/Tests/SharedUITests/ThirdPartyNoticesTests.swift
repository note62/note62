import Foundation
import Testing

@testable import SharedUI

/// The licenses of Lucide (ISC), Feather (MIT) and C4-PlantUML (MIT) have to travel with the apps (ADR 0011).
@Suite struct ThirdPartyNoticesTests {
    private static var root: URL {
        var url = URL(fileURLWithPath: #filePath)
        while !FileManager.default.fileExists(atPath: url.appendingPathComponent("project.yml").path), url.path != "/" {
            url.deleteLastPathComponent()
        }
        return url
    }

    private func notices() throws -> String {
        try String(contentsOf: Self.root.appendingPathComponent("THIRD_PARTY_NOTICES.md"), encoding: .utf8)
    }

    @Test func theFileCarriesTheTextsOfTheLicenses() throws {
        let text = try notices()
        #expect(text.contains("ISC License"))
        #expect(text.contains("Copyright (c) 2026 Lucide Icons and Contributors"))
        #expect(text.contains("Copyright (c) 2013-present Cole Bemis"))
        #expect(text.contains("The MIT License (MIT)"))
        #expect(text.contains("Ricardo Niepel"))
    }

    @Test func theFileNamesThePinnedLucideVersion() throws {
        let version = try String(
            contentsOf: Self.root.appendingPathComponent("Packages/IconKit/LUCIDE_VERSION"), encoding: .utf8
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(!version.isEmpty)
        #expect(try notices().contains("**\(version)**"))
    }

    @Test func everyAppBundlesTheFile() throws {
        let project = try String(contentsOf: Self.root.appendingPathComponent("project.yml"), encoding: .utf8)
        #expect(project.components(separatedBy: "path: THIRD_PARTY_NOTICES.md").count - 1 == 3)
    }

    @Test func aBundleWithoutTheFileHasNoText() {
        #expect(ThirdPartyNotices.text(in: Bundle(for: BundleToken.self)) == nil)
    }

    private final class BundleToken {}
}
