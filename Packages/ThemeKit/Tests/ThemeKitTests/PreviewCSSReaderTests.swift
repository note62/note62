import Foundation
import Testing

@testable import ThemeKit

// The CSS of a theme uses only what is in its package (docs/14).

private typealias Reason = PreviewCSSProblem.Reason

private func reason(_ css: String) -> Reason? { PreviewCSSReader.problem(in: css)?.reason }

private let remote = "https://example.invalid/a.png"

@Test(arguments: [
    "", "h1 { color: red }", "/* url(https://example.invalid) @import */ p { margin: 0 }",
    "p::before { content: \"https://example.invalid\" } a[href^=\"https://\"] { color: red }",
    "a:not([href^='https://']):is(:hover, :focus) { color: var(--x, rgb(1 2 3 / 50%)) }",
    "p { background: url(data:image/png;base64,iVBORw0KGgo=) }",
    "p { background: URL( 'data:image/svg+xml,%3Csvg xmlns=\"http://www.w3.org/2000/svg\"/%3E' /* x */ ) }",
    "p { background: -webkit-image-set(url(data:image/png,a) 1x, \"data:image/webp,b\" type(\"image/webp\") 2x) }",
    "@font-face { font-family: \"A\"; src: local(\"A\"), url(data:font/woff2;base64,AA==) format(\"woff2\");"
        + " unicode-range: U+0-7F, u+4?? }",
    "@font-face { font-family: B; src: url(data:application/font-woff;base64,AA==) }",
    "p { filter: url(#blur); clip-path: path(\"M0 0L1 1\"); mask: url('#m') }",
    "@media (min-width: 30em) and (prefers-color-scheme: dark) { p { width: calc(100% - 1.5e1px) } }",
    "@supports (content: \"x\") { p { color: red } } @layer a, b; @page :first { @top-left { content: \"a\" } }",
    "ol { list-style: symbols(cyclic \"*\" \"†\") } p { content: counters(a, \".\") attr(title, \"x\") }",
    ".caf\u{E9}, .\u{1F642}, .a\\:b, #\\31 0 { --quote: \"„\"; margin: -1px +.5em } u+abbr { color: red }",
    "<!-- p { color: red } -->", "p { color: red", "p { color: red } }", "a { background: linear-gradient(red, blue) }",
])
func theReaderAcceptsWhatStaysInThePackage(css: String) {
    #expect(reason(css) == nil, "\(css)")
}

@Test(arguments: [
    "@import \"a.css\";", "@import url(data:text/css,p{});", "@IMPORT 'https://example.invalid/a.css';",
    "@\\69mport \"a.css\";", "@\\000069 mport url(a.css);", "@/**/media{} @import/**/\"a.css\";",
    "p { color: red } @import \"late.css\";",
])
func anImportIsNeverAllowed(css: String) {
    let isImport = reason(css) == .importRule
    let isUnknown = if case .notUnderstood? = reason(css) { true } else { false }
    #expect(isImport || isUnknown, "\(css)")
}

@Test(arguments: [
    "p { background: url(\(remote)) }", "p { background: url( '\(remote)' ) }", "p { background: URL(\"\(remote)\") }",
    "p { background: \\75rl(\(remote)) }", "p { background: u\\72 l(\(remote)) }",
    "p { background: \\55\\52\\4c(\(remote)) }",
    "p { background: url(\\68ttps://example.invalid/a.png) }",
    "p { background: url(\"\\68\nttps://example.invalid/a.png\") }",
    "p { background: url(//example.invalid/a.png) }", "p { background: url(a.png) }", "p { background: url() }",
    "p { background: url(note62://vault/a.png) }", "p { background: url(file:///a.png) }",
    "p { background: url(/**/\(remote)) }", "p { background: url(' data:image/png,a') }",
    "p { background: url(data:text/html,a) }", "p { background: url(data:image/png) }",
    "p { background: url(data:,a) }",
    "p { background: image-set(\"\(remote)\" 1x) }", "p { background: -webkit-image-set('\(remote)' 1x) }",
    "p { background: image-set(\"data:image/png,a\" 1x, \"\(remote)\" 2x) }", "p { background: image(\"\(remote)\") }",
    "p { background: src(\"\(remote)\") }", "p { background: SRC( /**/ '\(remote)' ) }",
    "p { background: -webkit-cross-fade(url(data:image/png,a), url(\(remote)), 50%) }",
    "p { --image: url(\(remote)) }", "p { --image: image-set('\(remote)' 1x); background: var(--image) }",
    "@font-face { font-family: X; src: url(\(remote)) format(\"woff2\") }",
    "@property --a { syntax: \"<url>\"; inherits: false; initial-value: url(\(remote)) }",
    "p { cursor: url(data:image/png,a), url(\(remote)), auto }", "p { filter: progid:X(src='\(remote)') }",
    "p { background: unknown(\"\(remote)\") }", "p { color: red }\r\n\r\np { mask: url(\(remote)#a) }",
])
func anAddressOutsideThePackageIsFound(css: String) {
    let isAddress = if case .address? = reason(css) { true } else { false }
    #expect(isAddress, "\(css): \(String(describing: reason(css)))")
}

/// Forms whose address is worked out later, that engines read in different ways, or that nobody knows.
@Test(arguments: [
    "p { --a: \"\(remote)\"; background: image-set(var(--a) 1x) }", "p { background: src(var(--a)) }",
    "p { background: url(var(--a)) }", "p { background: image-set(attr(title) 1x) }",
    "p { background: image-set(env(a) 1x) }",
    "p { background: attr(title url) }", "p { background: attr(title type(<url>)) }", "p { background: --mine(\"a\") }",
    "@function --mine() { result: url(data:image/png,a) }", "@namespace svg \"http://www.w3.org/2000/svg\";",
    "@document url(\"https://example.invalid\") { p { color: red } }", "@unknown { }",
    "p { background: url(data:image/png,a b) }", "p { background: url(data:image/png,a\"b) }",
    "p { background: url('data:image/png,a' 1x) }", "p { background: url(data:image/png,a",
    "p { background: url('data:",
    "p { background: calc(1px", "/* open", "p { content: \"a\nb\" }", "p { x: calc(1px ] ) }",
    "p { unicode-range: U+aurl(\(remote)) }", "p { background: \u{D7}url(\(remote)) }", "p { color: \\",
])
func whatTheReaderDoesNotKnowIsNotAllowed(css: String) {
    #expect(reason(css) != nil, "\(css)")
}

/// A hash, a unit and a longer name are no functions called `url`; what follows them is read as CSS again.
@Test func theReaderDoesNotLoseTrackBehindAWordThatIsNoAddress() {
    for start in ["#url(", "1url(", "1e3url(", "-.5url("] {
        #expect(reason("p { a: \(start)/*) */); background: url(\(remote)) }") == .address(remote), "\(start)")
    }
}

@Test func theProblemNamesTheLineInEveryLanguage() {
    let css = "p { color: red }\r\n/* a\nb */\np { background: url(\(remote)) }"
    let problem = PreviewCSSReader.problem(in: css)
    #expect(problem == PreviewCSSProblem(line: 4, reason: .address(remote)))
    for language in ["en", "cs", "de", "es", "fr"] {
        for reason in [Reason.importRule, .address(remote), .notUnderstood("@x")] {
            let text = PreviewCSSProblem(line: 4, reason: reason).localizedDescription(languages: [language])
            #expect(text.contains("4") && !text.contains("%") && !text.contains("css.problem"), "\(text)")
        }
    }
}

/// The reader looks at all brackets around a token, so their number is limited: the time grows with the size only.
@Test func deepNestingIsRefusedAtOnce() {
    func nested(_ depth: Int, _ opener: String, _ closer: String) -> String {
        String(repeating: opener, count: depth) + String(repeating: closer, count: depth)
    }
    for (opener, closer) in [("calc(", ")"), ("(", ")"), ("[", "]"), ("{", "}")] {
        let limit = PreviewCSSReader.maxDepth
        #expect(PreviewCSSReader.problem(in: nested(limit, opener, closer)) == nil, "\(opener)")
        for depth in [limit + 1, 100_000] {
            let problem = PreviewCSSReader.problem(in: nested(depth, opener, closer))
            #expect(problem == PreviewCSSProblem(line: 1, reason: .notUnderstood(opener)), "\(opener) \(depth)")
        }
    }
    // Many brackets beside each other are no nesting.
    #expect(PreviewCSSReader.problem(in: String(repeating: "p{width:calc((1px))}", count: 20_000)) == nil)
}

@Test func randomCSSNeverCrashesTheReader() {
    let parts = [
        "url(", "\"", "'", ")", "(", "{", "}", "[", "]", "\\", "\n", "/*", "*/", "@", "import", "#", "u+", "a", "1",
        "-",
        "image-set(", "data:image/png,", ";", " ", "\u{0}", "\u{D7}", "é", "🙂", "var(", ".",
    ]
    var state: UInt64 = 11
    for _ in 0..<4000 {
        var css = ""
        for _ in 0..<12 {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            css += parts[Int((state >> 33) % UInt64(parts.count))]
        }
        _ = PreviewCSSReader.problem(in: css)
    }
}

// MARK: - In a theme

private func folder(css: String) throws -> URL {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("themekit-css-\(UUID().uuidString)").appendingPathComponent("mine")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try themeJSON(id: "mine").write(to: folder.appendingPathComponent("theme.json"))
    try Data(css.utf8).write(to: folder.appendingPathComponent("preview.css"))
    return folder
}

@Test func aThemeIsUsedWithoutAPreviewCSSThatLeavesThePackage() throws {
    let folder = try folder(css: "p { background: url(\(remote)) }")
    defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
    let loaded = try ThemeLoader.load(directory: folder)
    #expect(loaded.theme.id == "mine" && loaded.previewCSS == nil)
    #expect(loaded.previewCSSProblem == PreviewCSSProblem(line: 1, reason: .address(remote)))
    #expect(loaded.previewCSSNotice(languages: ["en"]) == "The theme \"Test\" is used without its preview.css.")
    // An export keeps the file, and the import says the same.
    let target = folder.deletingLastPathComponent().appendingPathComponent("installed")
    let imported = try ThemePackage.import(data: try ThemePackage.export(themeFolder: folder), into: target)
    #expect(imported == loaded)
    let file = target.appendingPathComponent("mine/preview.css")
    #expect(try String(contentsOf: file, encoding: .utf8) == "p { background: url(\(remote)) }")
}

@Test func aPreviewCSSOfThePackageIsUsedAsItIs() throws {
    let css = "p { background: url(data:image/png,a) }\n"
    let folder = try folder(css: css)
    defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
    let loaded = try ThemeLoader.load(directory: folder)
    #expect(loaded.previewCSS == css && loaded.previewCSSProblem == nil && loaded.previewCSSNotice() == nil)
}
