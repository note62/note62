import Foundation
import Testing

@testable import ThemeKit

private func theme(light tokens: String) throws -> Theme {
    try Theme(json: themeJSON(appearances: "[\"light\"]", extra: "\"tokens\": {\"light\": {\(tokens)}}"))
}

private func light(_ tokens: String) throws -> ResolvedTokens {
    try #require(try theme(light: tokens).resolved(.light))
}

@Test func theEndColorOfTheSidebarIsParsed() throws {
    let result = try light(##""sidebar": {"bg": "#D8F1F4", "bgEnd": "#CBDDF7"}"##)
    #expect(result[.sidebarBGEnd].hex == "#CBDDF7")
    #expect(ColorToken.sidebarBGEnd.rawValue == "sidebar.bgEnd")
}

@Test func anInvalidEndColorIsRejected() {
    #expect(throws: (any Error).self) { try theme(light: ##""sidebar": {"bgEnd": "blue"}"##) }
}

@Test func withoutAnEndColorThereIsNoGradient() throws {
    let result = try light(##""sidebar": {"bg": "#D8F1F4"}"##)
    #expect(result.gradientAreas.isEmpty)
    #expect(result[.sidebarBGEnd] == result[.sidebarBG])
    #expect(result[.railBG] == result[.chrome])
    #expect(result.gradientColors(of: .sidebar) == nil)
}

@Test func theRailAndTheToolbarShareTheGradient() throws {
    let result = try light(##""sidebar": {"bg": "#D8F1F4", "bgEnd": "#CBDDF7"}"##)
    #expect(result.gradientAreas == [.rail, .sidebar, .toolbar])
    #expect(result[.railBG].hex == "#D8F1F4")
    #expect(result.gradientColors(of: .rail)?.top.hex == "#D8F1F4")
    #expect(result.gradientColors(of: .rail)?.bottom.hex == "#CBDDF7")
    #expect(result.gradientColors(of: .tabBar) == nil)
}

@Test func aColorOfTheRailOrTheToolbarWinsForItsPart() throws {
    let result = try light(
        ##""sidebar": {"bgEnd": "#CBDDF7"}, "rail": {"bg": "#101010"}, "toolbar": {"bg": "#202020"}"##)
    #expect(result.gradientAreas == [.sidebar])
    #expect(result[.railBG].hex == "#101010")
    #expect(result[.toolbarBG].hex == "#202020")
}

@Test func theGradientStaysWithAnAccentOfTheUser() throws {
    let own = try theme(light: ##""sidebar": {"bgEnd": "#CBDDF7"}"##)
    let result = try #require(own.resolved(.light, accent: RGBA(hex: "#7030A0")))
    #expect(result.gradientAreas == [.rail, .sidebar, .toolbar])
}

@Test func theSidebarAndTheRailAreCheckedAgainstBothEndsAndTheMiddle() throws {
    let pair = ContrastPair(.sidebarFG, on: .sidebarBG, in: .sidebar)
    let tokens = ##""sidebar": {"fg": "#000000", "bg": "#FFFFFF", "bgEnd": "#000000"}"##
    #expect(!(try light(tokens)).contrast(of: pair).passes)
    let start = ##""sidebar": {"fg": "#FFFFFF", "bg": "#FFFFFF", "bgEnd": "#000000"}"##
    #expect(!(try light(start)).contrast(of: pair).passes)
    // Both ends pass, the middle does not: gray text between black and white.
    let middle = ##""sidebar": {"fg": "#777777", "bg": "#000000", "bgEnd": "#FFFFFF"}, "rail": {"icon": "#777777"}"##
    let result = try light(middle)
    #expect(result.contrast(of: pair).ratio < 1.5)
    #expect(result.contrast(of: ContrastPair(.railIcon, on: .railBG, in: .rail, minimum: 3)).ratio < 1.5)
}

@Test func theTopBarIsCheckedOnTheTopOfTheGradientOnly() throws {
    let result = try light(##""sidebar": {"bg": "#FFFFFF", "bgEnd": "#000000"}, "toolbar": {"fg": "#000000"}"##)
    #expect(result.backgrounds(of: .toolbar).map(\.hex) == ["#FFFFFF"])
    let pair = ContrastPair(.toolbarFG, on: .toolbarBG, in: .toolbar, minimum: Contrast.aaLargeText)
    #expect(result.contrast(of: pair).passes)
}

@Test func builtInThemesWithoutAnEndColorHaveNoGradient() throws {
    for theme in Theme.builtIn where theme.id != "ocean" {
        for appearance in Appearance.allCases {
            #expect(try #require(theme.resolved(appearance)).gradientAreas.isEmpty, "\(theme.id)")
        }
    }
}

private let oceanColors: [Appearance: [ColorToken: String]] = [
    .light: [
        .sidebarBG: "#D8F1F4", .sidebarBGEnd: "#CBDDF7", .sidebarFG: "#12303F", .sidebarMuted: "#46606F",
        .railIcon: "#46606F", .treeIcon: "#0B6E99", .treeSelectionBG: "#AFDCEB", .treeSelectionFG: "#0A4460",
        .railActiveBG: "#AFDCEB", .railIconActive: "#0A4460", .tabBarBG: "#EEF6F9", .statusBarBG: "#EEF6F9",
        .textMuted: "#566973", .statusBarFG: "#566973", .background: "#FBFDFE", .tabActiveBG: "#FBFDFE",
        .text: "#1B2A33", .accent: "#0A6C98", .tabActiveIndicator: "#0A6C98", .border: "#D3E1E8",
        .divider: "#D3E1E8", .tagBG: "#DDF0F3", .dateBG: "#DDF0F3", .tagFG: "#0B5F6B", .dateFG: "#0B5F6B",
        .codeBG: "#EAF3F6", .inspectorBG: "#F3F9FB",
    ],
    .dark: [
        .sidebarBG: "#1B4550", .sidebarBGEnd: "#182A4A", .sidebarFG: "#E3F1F5", .sidebarMuted: "#A3BECA",
        .railIcon: "#A3BECA", .treeIcon: "#6CC7E4", .treeSelectionBG: "#2A6076", .treeSelectionFG: "#FFFFFF",
        .railActiveBG: "#2A6076", .railIconActive: "#FFFFFF", .tabBarBG: "#152127", .statusBarBG: "#152127",
        .textMuted: "#95A9B2", .statusBarFG: "#95A9B2", .background: "#192529", .tabActiveBG: "#192529",
        .text: "#DCE7EB", .accent: "#62C0E2", .tabActiveIndicator: "#62C0E2", .border: "#2B3B42",
        .divider: "#2B3B42", .tagBG: "#1D4148", .dateBG: "#1D4148", .tagFG: "#8ADCE0", .dateFG: "#8ADCE0",
        .codeBG: "#223238", .inspectorBG: "#16222A",
    ],
]

@Test(arguments: Appearance.allCases)
func oceanHasTheApprovedColors(appearance: Appearance) throws {
    let ocean = try #require(Theme.builtIn.first { $0.id == "ocean" })
    let colors = try #require(ocean.resolved(appearance))
    for (token, hex) in try #require(oceanColors[appearance]) {
        #expect(colors[token].hex == hex, "\(token.rawValue)")
    }
    #expect(colors.gradientAreas == [.rail, .sidebar, .toolbar])
}

@Test func theEndColorTravelsWithAThemePackage() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let folder = root.appendingPathComponent("source/mine")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let tokens = ##""tokens": {"light": {"sidebar": {"bgEnd": "#CBDDF7"}}}"##
    try themeJSON(id: "mine", appearances: "[\"light\"]", extra: tokens)
        .write(to: folder.appendingPathComponent(ThemeLoader.themeFileName))
    let archive = try ThemePackage.export(themeFolder: folder)
    let loaded = try ThemePackage.import(data: archive, into: root.appendingPathComponent("installed"))
    let colors = try #require(loaded.theme.resolved(.light))
    #expect(colors[.sidebarBGEnd].hex == "#CBDDF7")
}
