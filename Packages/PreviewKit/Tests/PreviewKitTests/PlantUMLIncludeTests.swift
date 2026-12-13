import Foundation
import Testing

@testable import PreviewKit

/// `!include` in PlantUML diagrams (docs/04): the bundled C4-PlantUML library and the files of the vault. The reader
/// is a dictionary, so nothing here touches the disk, the network or the clock.
struct PlantUMLIncludeTests {
    typealias Include = PreviewDiagramInclude

    private static let c4Address = "https://raw.githubusercontent.com/plantuml-stdlib/C4-PlantUML"

    private func resolver(_ files: [String: PlantUMLIncludeFile] = [:]) -> PlantUMLIncludeResolver {
        PlantUMLIncludeResolver { files[$0] ?? .notFound }
    }

    private func text(_ files: [String: String]) -> PlantUMLIncludeResolver {
        resolver(files.mapValues { .text($0) })
    }

    private func result(_ source: String, in files: [String: String] = [:], from path: String = "N.md") -> Include {
        let results = text(files).resolve(in: source, from: path)
        return results.values.first ?? PreviewDiagramInclude(error: "no include found")
    }

    // MARK: the directive

    @Test func recognisesTheDirectivesAndTheirKey() {
        for name in ["!include", "!includeurl", "!include_once", "!include_many", "!includesub"] {
            let line = Substring("  \(name)\ta.puml  ")
            #expect(PlantUMLIncludeDirective.parse(line)?.argument == "a.puml", "\(name)")
            #expect(PlantUMLIncludeDirective.key(of: line) == "\(name)\ta.puml")
        }
        #expect(PlantUMLIncludeDirective.parse("!includes a.puml") == nil)
        #expect(PlantUMLIncludeDirective.parse("!include") == nil)
        #expect(PlantUMLIncludeDirective.parse("!include   ") == nil)
        #expect(PlantUMLIncludeDirective.parse("' !include a.puml") == nil)
        #expect(PlantUMLIncludeDirective.parse("!includesub a.puml!X")?.isSub == true)
    }

    @Test func aSourceWithoutIncludesCostsNothing() {
        let resolver = PlantUMLIncludeResolver { _ in
            Issue.record("nothing may be read")
            return .notFound
        }
        #expect(resolver.resolve(in: "```plantuml\nA -> B\n```\n", from: "N.md").isEmpty)
    }

    @Test func everyDistinctLineIsAnsweredOnce() {
        let results = text(["a.puml": "A"]).resolve(
            in: "!include a.puml\n  !include a.puml  \n!include b.puml\r\n", from: "N.md")
        #expect(Set(results.keys) == ["!include a.puml", "!include b.puml"])
        #expect(results["!include a.puml"]?.text == "A")
        #expect(results["!include b.puml"]?.error != nil)
    }

    // MARK: C4-PlantUML

    @Test func theBundledLibraryHasAllFilesAndTheLicence() throws {
        for name in PlantUMLIncludeLibrary.c4Files {
            let source = try #require(PlantUMLIncludeLibrary.source(of: name), "\(name)")
            #expect(source.contains("C4"), "\(name)")
        }
        let folder = try #require(Bundle.module.resourceURL).appendingPathComponent("plantuml-c4")
        let licence = try String(contentsOf: folder.appendingPathComponent("LICENSE"), encoding: .utf8)
        #expect(licence.hasPrefix("MIT License"))
    }

    @Test func standardLibraryFormAnswersFromTheBundledCopy() throws {
        for form in ["<C4/C4_Container>", "<C4/C4_Container.puml>"] {
            let found = result("!include \(form)")
            let text = try #require(found.text, "\(form): \(found.error ?? "")")
            #expect(text.contains("!procedure Container(") || text.contains("Container("), "\(form)")
            #expect(text.contains("Person("), "the chain Container -> Context -> C4 is expanded")
            #expect(!text.contains("!include"), "no include is left for the engine")
            #expect(!text.contains("%variable_exists(\"RELATIVE_INCLUDE\")"), "the run-from-GitHub construct is gone")
        }
    }

    @Test func everyFileOfTheLibraryExpandsWithoutIncludesLeft() throws {
        for name in PlantUMLIncludeLibrary.c4Files {
            let found = result("!include <C4/\(name)>")
            let text = try #require(found.text, "\(name): \(found.error ?? "")")
            #expect(!text.contains("!include"), "\(name)")
            #expect(text.utf8.count < 400_000, "\(name) is not expanded twice per level")
        }
    }

    @Test func wellKnownAddressesOfTheLibraryNeedNoNetwork() throws {
        let bundled = try #require(result("!include <C4/C4_Container>").text)
        for ref in ["master", "main", "v2.14.0", "v2.0.0"] {
            for directive in ["!include", "!includeurl"] {
                let found = result("\(directive) \(Self.c4Address)/\(ref)/C4_Container.puml")
                #expect(found.text == bundled, "\(directive) \(ref): \(found.error ?? "")")
            }
        }
    }

    @Test func otherAddressesAreRefusedWithAMessageAndNotFetched() throws {
        let addresses = [
            "https://example.com/a.puml",
            "http://raw.githubusercontent.com/plantuml-stdlib/C4-PlantUML/master/C4_Container.puml",
            "\(Self.c4Address)/master/Unknown.puml",
            "\(Self.c4Address)/master/sub/C4_Container.puml",
            "https://raw.githubusercontent.com/plantuml-stdlib/plantuml-stdlib/master/aws/AWSCommon.puml",
            "file:///etc/passwd",
        ]
        for address in addresses {
            let found = result("!include \(address)")
            #expect(found.text == nil, Comment(rawValue: address))
            let message = try #require(found.error, Comment(rawValue: address))
            #expect(message.contains(address))
        }
    }

    @Test func otherPartsOfTheStandardLibraryAreNotBundled() throws {
        for form in ["<aws/common>", "<C4/Nope>", "<C4>"] {
            let found = result("!include \(form)")
            #expect(found.text == nil, Comment(rawValue: form))
            let message = try #require(found.error, Comment(rawValue: form))
            #expect(message.contains(form))
        }
    }

    // MARK: files of the vault

    @Test func includesAFileNextToTheNote() {
        let found = result(
            "@startuml\n!include shared.puml\n@enduml", in: ["Folder/shared.puml": "skinparam x 1"],
            from: "Folder/Note.md")
        #expect(found.text == "skinparam x 1")
    }

    @Test func fallsBackToTheRootOfTheVault() {
        let found = result(
            "!include lib/shared.puml", in: ["lib/shared.puml": "root"], from: "Folder/Deep/Note.md")
        #expect(found.text == "root")
        // next to the note wins
        let near = result(
            "!include lib/shared.puml", in: ["lib/shared.puml": "root", "Folder/lib/shared.puml": "near"],
            from: "Folder/Note.md")
        #expect(near.text == "near")
    }

    @Test func parentFoldersAndDotsInsideTheVaultAreFine() {
        let found = result(
            "!include ../common/./shared.puml", in: ["common/shared.puml": "up"], from: "Folder/Note.md")
        #expect(found.text == "up")
    }

    @Test func aMissingFileIsAMessage() throws {
        let found = result("!include missing.puml")
        #expect(found.text == nil)
        let message = try #require(found.error)
        #expect(message.contains("missing.puml"))
    }

    @Test func includesNestAndRelativeNamesFollowTheIncludingFile() throws {
        let files = [
            "a/one.puml": "one\n!include two.puml\nafter",
            "a/two.puml": "two\n!include ../b/three.puml",
            "b/three.puml": "three",
        ]
        let found = result("!include a/one.puml", in: files, from: "Note.md")
        #expect(found.text == "one\ntwo\nthree\nafter", "\(found.error ?? "")")
    }

    @Test func aCycleIsAnErrorAndNeverLoopsForever() throws {
        let files = ["a.puml": "!include b.puml", "b.puml": "!include a.puml", "self.puml": "!include self.puml"]
        for name in ["a.puml", "self.puml"] {
            let found = result("!include \(name)", in: files)
            #expect(found.text == nil, Comment(rawValue: name))
            let message = try #require(found.error, Comment(rawValue: name))
            #expect(message.contains(".puml"))
        }
    }

    @Test func nestingStopsAtTheLimit() throws {
        var files: [String: String] = [:]
        for level in 0...(PlantUMLIncludeResolver.maxDepth + 2) {
            files["f\(level).puml"] = "!include f\(level + 1).puml"
        }
        files["f\(PlantUMLIncludeResolver.maxDepth + 3).puml"] = "end"
        #expect(result("!include f0.puml", in: files).text == nil)
        var shallow: [String: String] = [:]
        for level in 0..<(PlantUMLIncludeResolver.maxDepth - 1) {
            shallow["f\(level).puml"] = "!include f\(level + 1).puml"
        }
        shallow["f\(PlantUMLIncludeResolver.maxDepth - 1).puml"] = "end"
        #expect(result("!include f0.puml", in: shallow).text == "end")
    }

    @Test func tooMuchTextIsRefused() throws {
        let block = String(repeating: "x", count: 200_000)
        var files = ["big.puml": block]
        for index in 0..<6 { files["m\(index).puml"] = "!include big.puml" }
        files["many.puml"] = (0..<6).map { "!include m\($0).puml" }.joined(separator: "\n")
        let found = result("!include many.puml", in: files)
        #expect(found.text == nil)
        #expect(found.error != nil)
        let huge = String(repeating: "y", count: PlantUMLIncludeResolver.maxFileBytes + 1)
        #expect(result("!include huge.puml", in: ["huge.puml": huge]).text == nil)
    }

    @Test func pathsOutsideTheVaultAreRefusedWithoutReading() throws {
        let resolver = PlantUMLIncludeResolver { path in
            Issue.record("must not read \(path)")
            return .text("secret")
        }
        let arguments = [
            "../secret.puml", "../../secret.puml", "/etc/passwd", "~/x.puml", "a\\b.puml", ".note62/views/x.puml",
            "dir/.git/config", ".hidden.puml", "..",
        ]
        for argument in arguments {
            let found = try #require(resolver.resolve(in: "!include \(argument)", from: "Note.md").values.first)
            #expect(found.text == nil, Comment(rawValue: argument))
            #expect(found.error != nil, Comment(rawValue: argument))
        }
    }

    @Test func aCandidateAboveTheRootIsRefusedEvenFromAFolder() throws {
        let resolver = PlantUMLIncludeResolver { _ in .text("secret") }
        let found = try #require(resolver.resolve(in: "!include ../../x.puml", from: "A/Note.md").values.first)
        #expect(found.text == nil)
    }

    @Test func lockedAndUnreadableFilesAreMessages() throws {
        for (file, needle) in [
            (PlantUMLIncludeFile.locked, "locked.puml"), (.tooLarge, "locked.puml"), (.unreadable, "locked.puml"),
        ] {
            let found = try #require(
                resolver(["locked.puml": file]).resolve(in: "!include locked.puml", from: "N.md").values.first)
            #expect(found.text == nil)
            let message = try #require(found.error)
            #expect(message.contains(needle))
        }
    }

    @Test func selectorsAndSubpartsAreNotSupported() throws {
        for line in ["!include a.puml!1", "!include a.puml!NAME", "!includesub a.puml!PART"] {
            let found = result(line, in: ["a.puml": "A"])
            #expect(found.text == nil, Comment(rawValue: line))
            #expect(found.error != nil, Comment(rawValue: line))
        }
    }

    @Test func aFileOfTheVaultCannotImpersonateTheLibrary() throws {
        // a vault file named like a library file is a vault file; only `<C4/…>` and the addresses are the library
        let found = result("!include C4_Context.puml", in: ["C4_Context.puml": "mine"])
        #expect(found.text == "mine")
    }

    @Test func anIncludeInsideTheBundledLibraryNeverReachesIntoTheVault() throws {
        let resolver = PlantUMLIncludeResolver { path in
            Issue.record("the library must not read \(path)")
            return .notFound
        }
        let found = try #require(resolver.resolve(in: "!include <C4/C4_Component>", from: "N.md").values.first)
        #expect(found.text != nil)
    }

    // MARK: messages

    @Test func messagesAreLocalisedForBothLanguages() throws {
        let failures: [PlantUMLIncludeFailure] = [
            .remote("x"), .libraryMissing("x"), .notFound("x"), .outsideVault("x"), .cycle("x"), .tooDeep,
            .tooLarge("x"),
            .locked("x"), .unreadable("x"), .unsupported("x"),
        ]
        for failure in failures {
            let message = failure.message
            #expect(!message.hasPrefix("include."), "\(failure) has no translation")
            #expect(!message.contains("%@"), "\(failure)")
        }
        for language in ["cs", "en"] {
            let path = try #require(Bundle.module.path(forResource: language, ofType: "lproj"))
            let bundle = try #require(Bundle(path: path))
            for key in [
                "remote", "library", "notFound", "outside", "cycle", "depth", "tooLarge", "locked", "unreadable",
                "unsupported",
            ] {
                let value = bundle.localizedString(forKey: "include.\(key)", value: "MISSING", table: nil)
                #expect(value != "MISSING" && value.contains("%@"), "\(language) include.\(key)")
            }
        }
    }

    @Test func theEnvironmentCarriesTheAnswersToThePage() throws {
        var environment = PreviewEnvironment()
        #expect(environment.json["diagramIncludes"] == nil, "no answer yet: the page waits")
        environment.diagramIncludes = [
            "!include a.puml": PreviewDiagramInclude(text: "A"), "!include b.puml": PreviewDiagramInclude(error: "no"),
        ]
        let json = try #require(environment.json["diagramIncludes"] as? [String: [String: Any]])
        #expect(json["!include a.puml"]?["text"] as? String == "A")
        #expect(json["!include b.puml"]?["error"] as? String == "no")
    }
}
