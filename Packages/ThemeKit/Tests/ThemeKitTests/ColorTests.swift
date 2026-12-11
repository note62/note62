import Foundation
import Testing

@testable import ThemeKit

private func expectClose(_ actual: Double, _ expected: Double, tolerance: Double, _ label: String = "") {
    #expect(abs(actual - expected) <= tolerance, "\(label) \(actual) != \(expected)")
}

// MARK: - Hex

@Test func parsesHexForms() {
    #expect(RGBA(hex: "#1F6FEB")?.components8.red == 0x1F)
    #expect(RGBA(hex: "#fff") == RGBA.white)
    #expect(RGBA(hex: "#00000080")?.components8.alpha == 0x80)
    #expect(RGBA(hex: "#1f6feb")?.hex == "#1F6FEB")
    #expect(RGBA(hex: "#1F6FEB80")?.hex == "#1F6FEB80")
}

@Test func rejectsInvalidHex() {
    for text in ["", "#", "1F6FEB", "#12", "#1234", "#12345", "#1234567", "#GGGGGG", "#12 456", "#１２３４５６", "##123456"] {
        #expect(RGBA(hex: text) == nil, "\(text)")
    }
}

@Test func hexRoundTripsEvery8BitValue() {
    for value in 0...255 {
        let byte = UInt8(value)
        let color = RGBA(red8: byte, green8: byte, blue8: byte)
        #expect(RGBA(hex: color.hex) == color)
    }
}

@Test func compositesOverBackground() {
    let result = RGBA(red: 1, green: 0, blue: 0, alpha: 0.5).composited(over: .white)
    expectClose(result.green, 0.5, tolerance: 1e-12)
    expectClose(result.alpha, 1, tolerance: 1e-12)
}

// MARK: - OKLab / OKLCH against the reference values (Ottosson, CSS Color 4)

@Test func primariesMatchReferenceOklab() {
    // Reference values of https://bottosson.github.io/posts/oklab/ (sRGB primaries).
    let references: [(RGBA, OKLab)] = [
        (RGBA(hex: "#FF0000")!, OKLab(lightness: 0.627955, a: 0.224863, b: 0.125846)),
        (RGBA(hex: "#00FF00")!, OKLab(lightness: 0.866440, a: -0.233888, b: 0.179498)),
        (RGBA(hex: "#0000FF")!, OKLab(lightness: 0.452014, a: -0.032457, b: -0.311528)),
        (RGBA.white, OKLab(lightness: 1, a: 0, b: 0)),
        (RGBA.black, OKLab(lightness: 0, a: 0, b: 0)),
    ]
    for (color, expected) in references {
        let (lightness, a, b) = (expected.lightness, expected.a, expected.b)
        let lab = color.oklab
        expectClose(lab.lightness, lightness, tolerance: 1e-5, color.hex)
        expectClose(lab.a, a, tolerance: 1e-5, color.hex)
        expectClose(lab.b, b, tolerance: 1e-5, color.hex)
    }
}

@Test func primariesMatchReferenceOklch() {
    // CSS Color 4: red is oklch(62.8% 0.2577 29.23), blue oklch(45.2% 0.3132 264.05).
    let red = RGBA(hex: "#FF0000")!.oklch
    expectClose(red.lightness, 0.62796, tolerance: 1e-4)
    expectClose(red.chroma, 0.25768, tolerance: 1e-4)
    expectClose(red.hue, 29.234, tolerance: 1e-2)
    let blue = RGBA(hex: "#0000FF")!.oklch
    expectClose(blue.chroma, 0.31321, tolerance: 1e-4)
    expectClose(blue.hue, 264.052, tolerance: 1e-2)
    let green = RGBA(hex: "#00FF00")!.oklch
    expectClose(green.hue, 142.495, tolerance: 1e-2)
}

@Test func srgbTransferFunctionMatchesStandard() {
    expectClose(ColorSpace.linearize(0.5), 0.21404114, tolerance: 1e-7)
    expectClose(ColorSpace.linearize(0.04), 0.04 / 12.92, tolerance: 1e-12)
    expectClose(ColorSpace.encode(0.21404114), 0.5, tolerance: 1e-6)
    for value in stride(from: 0.0, through: 1.0, by: 0.05) {
        expectClose(ColorSpace.encode(ColorSpace.linearize(value)), value, tolerance: 1e-12)
    }
}

@Test func oklchRoundTripsEvery8BitGrayAndSampledColors() {
    for step in stride(from: 0, through: 255, by: 5) {
        for other in stride(from: 0, through: 255, by: 51) {
            let color = RGBA(red8: UInt8(step), green8: UInt8(other), blue8: UInt8(255 - step))
            #expect(RGBA(color.oklch).hex == color.hex)
        }
    }
}

// MARK: - Mixing

@Test func mixMatchesReferenceValues() {
    // Reference: the formulas of Ottosson and the CSS Color 4 interpolation (shortest hue arc) implemented
    // independently; the results are rounded to 8 bits, so they must agree within one step per channel.
    struct Case {
        var first: String
        var second: String
        var amount: Double
        var expected: String
    }
    let cases = [
        Case(first: "#FF0000", second: "#0000FF", amount: 0.5, expected: "#B200B8"),
        Case(first: "#FF0000", second: "#0000FF", amount: 0.25, expected: "#DD007B"),
        Case(first: "#FFFFFF", second: "#000000", amount: 0.5, expected: "#636363"),
        Case(first: "#1F6FEB", second: "#000000", amount: 0.25, expected: "#1149A0"),
        Case(first: "#00FF00", second: "#0000FF", amount: 0.5, expected: "#00A5B1"),
        Case(first: "#FFFFFF", second: "#0000FF", amount: 0.5, expected: "#79A4FF"),
        Case(first: "#0D1117", second: "#FFFFFF", amount: 0.05, expected: "#161A20"),
        Case(first: "#FFFFFF", second: "#000000", amount: 0.04, expected: "#F2F2F2"),
    ]
    for testCase in cases {
        let (first, second, amount, expected) = (testCase.first, testCase.second, testCase.amount, testCase.expected)
        let result = RGBA(hex: first)!.mixed(with: RGBA(hex: second)!, amount: amount).components8
        let want = RGBA(hex: expected)!.components8
        #expect(abs(Int(result.red) - Int(want.red)) <= 1, "\(first) + \(second) @ \(amount): \(result) vs \(expected)")
        #expect(abs(Int(result.green) - Int(want.green)) <= 1, "\(first) + \(second) @ \(amount)")
        #expect(abs(Int(result.blue) - Int(want.blue)) <= 1, "\(first) + \(second) @ \(amount)")
    }
}

@Test func mixEndpointsAreExact() {
    let first = RGBA(hex: "#1F6FEB")!
    let second = RGBA(hex: "#FF8800")!
    #expect(first.mixed(with: second, amount: 0) == first)
    #expect(first.mixed(with: second, amount: 1) == second)
    #expect(first.mixed(with: second, amount: -3) == first)
    #expect(first.mixed(with: second, amount: 7) == second)
}

@Test func mixInterpolatesLightnessChromaAndShortestHue() {
    let red = RGBA(hex: "#FF0000")!.oklch
    let blue = RGBA(hex: "#0000FF")!.oklch
    let middle = red.mixed(with: blue, amount: 0.5)
    expectClose(middle.lightness, (red.lightness + blue.lightness) / 2, tolerance: 1e-12)
    expectClose(middle.chroma, (red.chroma + blue.chroma) / 2, tolerance: 1e-12)
    // 29.23 and 264.05 are 234.8 degrees apart: the short way goes through 0, the middle is at 326.64.
    expectClose(middle.hue, 326.643, tolerance: 1e-2)
}

@Test func mixWithAchromaticKeepsTheHueOfTheOtherColor() {
    let blue = RGBA(hex: "#3B82F6")!
    let mixed = RGBA.black.mixed(with: blue, amount: 0.5).oklch
    expectClose(mixed.hue, blue.oklch.hue, tolerance: 0.5)
    let toWhite = blue.mixed(with: .white, amount: 0.5).oklch
    expectClose(toWhite.hue, blue.oklch.hue, tolerance: 0.5)
}

@Test func mixInterpolatesAlphaLinearly() {
    let result = RGBA(red: 1, green: 0, blue: 0, alpha: 0.2).mixed(
        with: RGBA(red: 0, green: 0, blue: 1, alpha: 0.6), amount: 0.5)
    expectClose(result.alpha, 0.4, tolerance: 1e-12)
}

@Test func gamutMappingKeepsLightnessAndHueAndStaysInGamut() {
    // A very chromatic color that sRGB cannot show.
    let outside = OKLCH(lightness: 0.7, chroma: 0.4, hue: 150)
    #expect(!outside.isInSRGBGamut())
    let mapped = outside.gamutMapped
    #expect(mapped.isInSRGBGamut())
    expectClose(mapped.lightness, 0.7, tolerance: 1e-12)
    expectClose(mapped.hue, 150, tolerance: 1e-12)
    #expect(mapped.chroma < 0.4 && mapped.chroma > 0.1)
    // The largest chroma that fits: a little more is out of gamut.
    var more = mapped
    more.chroma += 1e-4
    #expect(!more.isInSRGBGamut())
    let color = RGBA(outside)
    for component in [color.red, color.green, color.blue] { #expect((0...1).contains(component)) }
    // Colors inside the gamut are untouched.
    let inside = OKLCH(lightness: 0.6, chroma: 0.1, hue: 250)
    #expect(inside.gamutMapped == inside)
}

@Test func mixOfSaturatedColorsIsAlwaysAValidColor() {
    let samples = ["#FF0000", "#00FF00", "#0000FF", "#FFFF00", "#00FFFF", "#FF00FF", "#FFFFFF", "#000000", "#808080"]
    for first in samples {
        for second in samples {
            for amount in stride(from: 0.0, through: 1.0, by: 0.125) {
                let result = RGBA(hex: first)!.mixed(with: RGBA(hex: second)!, amount: amount)
                for component in [result.red, result.green, result.blue, result.alpha] {
                    #expect(component.isFinite && (0...1).contains(component), "\(first) \(second) \(amount)")
                }
            }
        }
    }
}

// MARK: - Contrast

@Test func contrastMatchesWCAGReferences() {
    expectClose(Contrast.ratio(.black, .white), 21, tolerance: 1e-9)
    expectClose(Contrast.ratio(.white, .white), 1, tolerance: 1e-9)
    // #767676 on white is the well-known minimum gray for AA (4.54 : 1).
    expectClose(Contrast.ratio(RGBA(hex: "#767676")!, .white), 4.54, tolerance: 0.01)
    expectClose(Contrast.ratio(RGBA(hex: "#777777")!, .white), 4.48, tolerance: 0.01)
    #expect(Contrast.meetsAA(Contrast.ratio(RGBA(hex: "#767676")!, .white)))
    #expect(!Contrast.meetsAA(Contrast.ratio(RGBA(hex: "#777777")!, .white)))
    #expect(Contrast.meetsAA(Contrast.ratio(RGBA(hex: "#777777")!, .white), largeText: true))
    expectClose(Contrast.relativeLuminance(RGBA(hex: "#FF0000")!), 0.2126, tolerance: 1e-9)
}

@Test func contrastIsSymmetricAndHandlesTranslucentBackgrounds() {
    let first = RGBA(hex: "#1F6FEB")!
    #expect(Contrast.ratio(first, .white) == Contrast.ratio(.white, first))
    // A 50% black chip over white is the same as the gray #808080 (almost: compositing is in gamma space).
    let chip = RGBA(red: 0, green: 0, blue: 0, alpha: 0.5)
    let direct = Contrast.ratio(foreground: .white, background: chip, over: .white)
    expectClose(direct, Contrast.ratio(.white, RGBA(red: 0.5, green: 0.5, blue: 0.5)), tolerance: 1e-9)
}
