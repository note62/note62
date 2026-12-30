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
        let results = text(files).resolve(diagramSource: source, from: path)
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
        #expect(resolver.resolve(blocks: ["A -> B\n"], from: "N.md").isEmpty)
    }

    @Test func everyDistinctLineIsAnsweredOnce() {
        let results = text(["a.puml": "A"]).resolve(
            diagramSource: "!include a.puml\n  !include a.puml  \n!include b.puml\r\n", from: "N.md")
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
            let found = try #require(
                resolver.resolve(diagramSource: "!include \(argument)", from: "Note.md").values.first)
            #expect(found.text == nil, Comment(rawValue: argument))
            #expect(found.error != nil, Comment(rawValue: argument))
        }
    }

    @Test func aCandidateAboveTheRootIsRefusedEvenFromAFolder() throws {
        let resolver = PlantUMLIncludeResolver { _ in .text("secret") }
        let found = try #require(
            resolver.resolve(diagramSource: "!include ../../x.puml", from: "A/Note.md").values.first)
        #expect(found.text == nil)
    }

    @Test func lockedAndUnreadableFilesAreMessages() throws {
        for (file, needle) in [
            (PlantUMLIncludeFile.locked, "locked.puml"), (.tooLarge, "locked.puml"), (.unreadable, "locked.puml"),
        ] {
            let found = try #require(
                resolver(["locked.puml": file]).resolve(diagramSource: "!include locked.puml", from: "N.md").values
                    .first)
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
        let found = try #require(
            resolver.resolve(diagramSource: "!include <C4/C4_Component>", from: "N.md").values.first)
        #expect(found.text != nil)
    }

    // MARK: what the page sees of the note

    @Test func linesInAQuoteOrACalloutAreAnsweredLikeThePageSeesThem() {
        let source = "> !include <C4/C4_Container>\n>> !include a.puml\n"
        let results = text(["a.puml": "A"]).resolve(blocks: [source], from: "N.md")
        func answer(_ line: String) -> PreviewDiagramInclude? {
            results[PlantUMLIncludeResolver.answerKey(block: source, line: line)]
        }
        #expect(results.count == 2)
        #expect(answer("!include <C4/C4_Container>")?.text?.contains("Person(") == true)
        #expect(answer("!include a.puml")?.text == "A")
    }

    @Test func aLineInABlockCommentIsNotReadButTheFileStaysValid() {
        let source = "@startuml\n/'\n!include missing.puml\n'/\nA -> B\n@enduml"
        let results = text([:]).resolve(diagramSource: source, from: "N.md")
        #expect(results["!include missing.puml"]?.text == "!include missing.puml", "kept inside the comment")
        #expect(results["!include missing.puml"]?.error == nil)
        // a one line comment and a comment that closes on its own line
        let more = "/' !include one.puml '/\n' /' !include two.puml\n!include three.puml"
        let found = text(["three.puml": "3"]).resolve(diagramSource: more, from: "N.md")
        #expect(found["!include three.puml"]?.text == "3")
    }

    @Test func aRealIncludeBeatsTheSameLineInAComment() {
        let source = "/'\n!include missing.puml\n'/\n!include missing.puml"
        let results = text([:]).resolve(diagramSource: source, from: "N.md")
        #expect(results["!include missing.puml"]?.error != nil)
    }

    @Test func aFailureInABranchBecomesAnAssertionThatFailsOnlyWhenTheBranchRuns() {
        for open in ["!if (1==0)", "!ifdef NOPE", "!ifndef NOPE"] {
            let source = "\(open)\n!include missing.puml\n!endif\n"
            let found = text([:]).resolve(diagramSource: source, from: "N.md")["!include missing.puml"]
            #expect(found?.error == nil, Comment(rawValue: open))
            #expect(found?.text?.hasPrefix("!assert 1 == 2 : \"") == true, Comment(rawValue: open))
        }
        // after !endif the include is real again
        let after = text([:]).resolve(diagramSource: "!if (1==0)\n!endif\n!include missing.puml", from: "N.md")
        #expect(after["!include missing.puml"]?.error != nil)
        let elseBranch = text([:]).resolve(
            diagramSource: "!if (1==0)\n!else\n!include missing.puml\n!endif", from: "N.md")
        #expect(elseBranch["!include missing.puml"]?.error == nil)
    }

    @Test func aFailureInAnIncludedFileFollowsTheSameRules() throws {
        let files = [
            "outer.puml": "!if (1==0)\n!include missing.puml\n!endif\n/'\n!include other.puml\n'/\nok",
            "bad.puml": "!include missing.puml",
        ]
        let outer = result("!include outer.puml", in: files)
        let body = try #require(outer.text, Comment(rawValue: outer.error ?? ""))
        #expect(body.contains("!assert 1 == 2") && body.contains("!include other.puml") && body.hasSuffix("ok"))
        #expect(result("!include bad.puml", in: files).error != nil, "a real include in the file still fails")
        // inside a branch of the includer even a real include of the file only asserts
        let guarded = result("!ifdef X\n!include bad.puml\n!endif", in: files)
        #expect(guarded.text?.contains("!assert 1 == 2") == true)
    }

    @Test func anIncludedDiagramFileContributesItsInside() {
        let files = [
            "whole.puml": "@startuml\nskinparam x 1\n@enduml\n@startuml second\nskinparam y 2\n@enduml",
            "open.puml": "@startuml\nskinparam z 3",
            "plain.puml": "skinparam w 4",
            "lines.puml": "' head\n@startuml\n!include plain.puml\n@enduml\n' tail",
        ]
        #expect(result("!include whole.puml", in: files).text == "skinparam x 1")
        #expect(result("!include open.puml", in: files).text == "skinparam z 3")
        #expect(result("!include plain.puml", in: files).text == "skinparam w 4")
        #expect(result("!include lines.puml", in: files).text == "skinparam w 4", "nested includes still expand")
    }

    @Test func aMissingFileInAProcedureOrFunctionFailsOnlyWhenTheBodyRuns() {
        // the engine stores the body and asks for the file only when the procedure is called
        let sources = [
            "!procedure foo()\n!include missing.puml\n!endprocedure",
            "!unquoted procedure foo()\n!include missing.puml\n!endprocedure",
            "!function $f()\n!include missing.puml\n!return 1\n!endfunction",
            "!procedure outer()\n!procedure inner()\n!include missing.puml\n!endprocedure",
        ]
        for source in sources {
            let found = text([:]).resolve(diagramSource: source, from: "N.md")["!include missing.puml"]
            #expect(found?.error == nil, Comment(rawValue: source))
            #expect(found?.text?.hasPrefix("!assert 1 == 2 : \"") == true, Comment(rawValue: source))
        }
        // a one line function has no body, the first end of a definition ends it, a comment is not a definition
        let outside = [
            "!function $f() !return 1\n!include missing.puml",
            "!procedure foo()\n!endprocedure\n!include missing.puml",
            "!procedure outer()\n!procedure inner()\n!endprocedure\n!include missing.puml\n!endprocedure",
            "/'\n!procedure foo()\n'/\n!include missing.puml",
        ]
        for source in outside {
            let found = text([:]).resolve(diagramSource: source, from: "N.md")["!include missing.puml"]
            #expect(found?.error != nil, Comment(rawValue: source))
        }
    }

    // MARK: blocks of a note

    @Test func eachBlockIsReadOnItsOwnAndProseBeforeItSaysNothing() {
        // the blocks come from the Markdown parser, so what is between them (prose with a comment mark) never arrives
        let blocks = ["!include a.puml\n", "/'\n!include b.puml\n", "!include c.puml\n"]
        let results = text(["a.puml": "A", "b.puml": "B", "c.puml": "C"]).resolve(blocks: blocks, from: "N.md")
        func answer(_ block: Int, _ line: String) -> PreviewDiagramInclude? {
            results[PlantUMLIncludeResolver.answerKey(block: blocks[block], line: line)]
        }
        #expect(answer(0, "!include a.puml")?.text == "A")
        #expect(answer(1, "!include b.puml")?.text == "!include b.puml", "it is a comment up to the end of its block")
        #expect(answer(2, "!include c.puml")?.text == "C", "a comment does not run into the next block")
    }

    @Test func theSameLineInTwoBlocksIsAnsweredForEachBlockOnItsOwn() {
        // a line that is inert in one block (a comment, a procedure nobody calls) and real in the other, and the file
        // is missing: only the real block fails, whichever comes first
        let line = "!include missing.puml"
        let inert = [
            "/'\n\(line)\n'/", "!procedure p()\n\(line)\n!endprocedure", "!while (0)\n\(line)\n!endwhile",
            "!if (1==0)\n\(line)\n!endif",
        ]
        let real = "A -> B\n\(line)"
        for block in inert {
            for blocks in [[block, real], [real, block]] {
                let results = text([:]).resolve(blocks: blocks, from: "N.md")
                let inertAnswer = results[PlantUMLIncludeResolver.answerKey(block: block, line: line)]
                let realAnswer = results[PlantUMLIncludeResolver.answerKey(block: real, line: line)]
                #expect(inertAnswer?.error == nil, Comment(rawValue: block))
                #expect(inertAnswer?.text != nil, Comment(rawValue: block))
                #expect(realAnswer?.error != nil, Comment(rawValue: block))
            }
        }
    }

    @Test func aDiagramFileIsReadAsAWholeAndItsStateStaysInIt() {
        let resolver = text(["a.puml": "A"])
        let source = "@startuml\n!include a.puml\n@enduml\n"
        #expect(resolver.resolve(diagramSource: source, from: "d.puml")["!include a.puml"]?.text == "A")
        let asBlock = resolver.resolve(blocks: [source], from: "d.puml")
        #expect(Array(asBlock.values) == Array(resolver.resolve(diagramSource: source, from: "d.puml").values))
    }

    // MARK: the scanner

    @Test func theScannerKnowsCommentsAndBranches() {
        var scanner = PlantUMLLineScanner()
        func kind(_ line: String) -> String {
            switch scanner.scan(Substring(line)) {
            case .comment: "comment"
            case .include(_, let isConditional): isConditional ? "conditional" : "include"
            case .other: "other"
            }
        }
        #expect(kind("!include a") == "include")
        #expect(kind("/' start") == "comment")
        #expect(kind("!include a") == "comment")
        #expect(kind("end '/") == "comment")
        #expect(kind("!include a") == "include")
        #expect(kind("!if (x)") == "other")
        #expect(kind("  !include a") == "conditional")
        #expect(kind("!if(y)") == "other")
        #expect(kind("!endif") == "other")
        #expect(kind("!include a") == "conditional")
        #expect(kind("!endif") == "other")
        #expect(kind("!endif") == "other", "too many endif never go below zero")
        #expect(kind("!iffy") == "other")
        #expect(kind("!include a") == "include")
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
        for language in Bundle.module.localizations {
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
            "N.md": [
                "!include a.puml": PreviewDiagramInclude(text: "A"),
                "!include b.puml": PreviewDiagramInclude(error: "no"),
            ]
        ]
        let json = try #require(environment.json["diagramIncludes"] as? [String: [String: [String: Any]]])
        #expect(json["N.md"]?["!include a.puml"]?["text"] as? String == "A")
        #expect(json["N.md"]?["!include b.puml"]?["error"] as? String == "no")
    }
}
