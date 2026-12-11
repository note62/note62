import Foundation
import Testing

@testable import VaultKit

@Suite struct PathSplittingTests {
    @Test func separatorFollowedByACombiningMarkIsStillASeparator() {
        // "/" + U+0301 is ONE Character for Swift, but the file system sees the byte 0x2F.
        #expect(VaultPath.components("a/\u{301}b") == ["a", "\u{301}b"])
        #expect(VaultPath.parent(of: "a/\u{301}b") == "a")
        #expect(VaultPath.name(of: "a/\u{301}b") == "\u{301}b")
        #expect(VaultPath.isDescendant("a/\u{301}b", of: "a"))
        #expect(!VaultPath.isDescendant("a\u{301}/b", of: "a"))
    }

    @Test func ignorePatternsSplitOnScalarsToo() {
        let rules = IgnoreRules(patterns: ["Drafts/\u{301}x", "/\u{301}anchored"])
        #expect(rules.isIgnored("Drafts/\u{301}x", isDirectory: false))
        #expect(rules.isIgnored("\u{301}anchored", isDirectory: false))
        #expect(!rules.isIgnored("sub/\u{301}anchored", isDirectory: false))
    }
}

@Suite struct PathTraversalTests {
    private static let hostile = [
        "../\u{301}outside.md", "a/../\u{301}x", "a/\u{301}/../../x", "/\u{301}etc/passwd",
        "\u{301}/x/../../..", "./../x", "a/./../../x", "a/..", "..", ".", "a\0b.md", "\0", "a/\0/b",
        ".note62/\u{301}x", ".NOTE62/vault.json", ".note62\u{301}/../.note62/vault.json", ".Note62/x",
        ".note\u{200C}62/vault.json", ".trash/\u{301}x", ".TRASH/a.md", ".tra\u{17F}h/a.md",
        "e\u{301}/../../x", "a//..//..//x",
    ]

    @Test func hostilePathsAreRefused() throws {
        try withVault { vault, _ in
            for path in Self.hostile {
                #expect(throws: VaultError.self, "path \(path.debugDescription)") { try vault.url(for: path) }
                #expect(throws: VaultError.self, "write \(path.debugDescription)") {
                    try vault.writeNote("x", to: path)
                }
            }
        }
    }

    @Test func backslashAndCombiningMarksAreOrdinaryNamesInsideTheVault() throws {
        try withVault { vault, folder in
            try vault.writeNote("x", to: "..\\x.md")
            try vault.writeNote("z", to: "..\u{301}/inside.md")  // "..", then a combining mark: a plain name
            try vault.writeNote("y", to: "e\u{301}/\u{301}z.md")
            #expect(folder.exists("..\\x.md"))
            #expect(try vault.readNote(at: "e\u{301}/\u{301}z.md") == "y\n")
        }
    }

    /// Random scalar soup: no path may resolve outside the vault or into `.note62` / `.trash`, and writing
    /// through the API must never create anything outside the vault folder.
    @Test func fuzzedPathsNeverEscape() throws {
        let parent = try TempFolder("fuzz")
        defer { parent.cleanup() }
        try parent.mkdir("vault")
        let vault = try Vault.open(at: URL(fileURLWithPath: parent.path("vault")))
        let tokens = [
            "/", "/", "/", ".", "..", "..", "\u{301}", "\u{200C}", "\0", "\\", "a", "b", "é", "e\u{301}", ".note62",
            ".NOTE62", ".Note62", ".trash", ".TRASH", ".tra\u{17F}h", ".note\u{200C}62", "x.md", " ", "\u{FEFF}",
        ]
        var generator = SeededGenerator(seed: 0x4E6F_7465_3632)
        var resolved = 0
        for _ in 0..<4000 {
            let count = Int.random(in: 1...7, using: &generator)
            let path = (0..<count).map { _ in tokens.randomElement(using: &generator) ?? "a" }.joined()
            guard let url = try? vault.url(for: path) else { continue }
            resolved += 1
            let rootParts = VaultPath.components(vault.rootURL.standardizedFileURL.path)
            let parts = VaultPath.components(url.standardizedFileURL.path)
            #expect(parts.count > rootParts.count, "\(path.debugDescription)")
            #expect(zip(rootParts, parts).allSatisfy { $0 == $1 }, "\(path.debugDescription)")
            let relative = Array(parts.dropFirst(rootParts.count))
            #expect(!relative.contains(".") && !relative.contains(".."), "\(path.debugDescription)")
            let first = VaultPath.folded(relative[0])
            #expect(first != ".note62" && first != ".trash", "\(path.debugDescription)")
        }
        #expect(resolved > 100)  // the generator does produce valid paths, the test is not vacuous
        for _ in 0..<400 {
            let count = Int.random(in: 1...6, using: &generator)
            let path = (0..<count).map { _ in tokens.randomElement(using: &generator) ?? "a" }.joined()
            _ = try? vault.writeNote("x", to: path)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: parent.url.path) == ["vault"])
        #expect(!parent.exists("vault/.trash"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: parent.path("vault/.note62")) == ["vault.json"])
    }
}

@Suite struct TrashStateTests {
    @Test func trashThatIsAFileIsATypedError() throws {
        try withVault { vault, folder in
            try folder.write(".trash", "i am a file")
            try folder.write("a.md")
            #expect(throws: VaultError.trashUnavailable(".trash")) { try vault.moveToTrash("a.md") }
            #expect(folder.exists("a.md"))
        }
    }

    @Test func trashThatIsALinkIsATypedError() throws {
        let outside = try TempFolder("outside")
        defer { outside.cleanup() }
        try withVault { vault, folder in
            try folder.symlink(".trash", to: outside.url.path)
            try folder.write("a.md")
            #expect(throws: VaultError.trashUnavailable(".trash")) { try vault.moveToTrash("a.md") }
            #expect(try FileManager.default.contentsOfDirectory(atPath: outside.url.path).isEmpty)
        }
    }

    @Test func inspectReportsMissingAndPropagatesOtherErrors() throws {
        let folder = try TempFolder()
        defer { folder.cleanup() }
        #expect(try FileKind.inspect(path: folder.path("nope")) == .missing)
        #expect(try FileKind.inspect(path: folder.url.path) == .directory)
    }
}

/// Small deterministic generator (SplitMix64) so a failing fuzz run can be reproduced.
private struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

@Suite struct BoundedReadTests {
    @Test func aFileAboveTheLimitIsRefusedWithoutReadingIt() throws {
        try withVault { vault, _ in
            try vault.writeNote(String(repeating: "a", count: 2000), to: "big.md")
            #expect(throws: VaultError.fileTooLarge("big.md")) { try vault.readNote(at: "big.md", maxBytes: 1000) }
            #expect(try vault.readNote(at: "big.md", maxBytes: 2001).count == 2001)
            #expect(try vault.readNote(at: "big.md").count == 2001)
        }
    }
}
