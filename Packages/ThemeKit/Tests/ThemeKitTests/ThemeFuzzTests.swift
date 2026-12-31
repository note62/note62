import Foundation
import Testing

@testable import ThemeKit

/// A small deterministic generator (SplitMix64), so a failure can be reproduced.
private struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

private let words = [
    "accent", "background", "tag", "fg", "bg", "mix", "alpha", "syntax", "highlight", "bold", "tokens", "light", "dark",
    "options", "id", "label", "type", "default", "min", "max", "choices", "fonts", "ui", "appearances", "#FFF", "#12",
    "toggle", "slider", "select", "color", "folders", "x", "", "text", "heading", "chrome", "\u{0}", "é", "🙂",
    "schemaVersion", "style", "ribbon", "width", "item", "stripe", "corners", "round", "rail", "bgEnd", "prominent",
    "card", "calendar", "todayBg", "menuWindow", "box",
]

private func randomValue(_ generator: inout SeededGenerator, depth: Int) -> String {
    let kinds = depth > 5 ? 5 : 7
    switch Int.random(in: 0..<kinds, using: &generator) {
    case 0: return "null"
    case 1: return Bool.random(using: &generator) ? "true" : "false"
    case 2: return ["0", "1", "-1", "0.5", "1.5", "1e999", "-0", "3"].randomElement(using: &generator)!
    case 3, 4:
        return "\"" + words.randomElement(using: &generator)!.replacingOccurrences(of: "\u{0}", with: "\\u0000") + "\""
    case 5:
        let items = (0..<Int.random(in: 0...4, using: &generator)).map { _ in randomValue(&generator, depth: depth + 1)
        }
        return "[" + items.joined(separator: ",") + "]"
    default:
        let members = (0..<Int.random(in: 0...5, using: &generator)).map { _ -> String in
            let key = words.randomElement(using: &generator)!.replacingOccurrences(of: "\u{0}", with: "\\u0000")
            return "\"\(key)\":" + randomValue(&generator, depth: depth + 1)
        }
        return "{" + members.joined(separator: ",") + "}"
    }
}

@Test func randomJSONNeverCrashes() {
    var generator = SeededGenerator(state: 42)
    for _ in 0..<3000 {
        let text = randomValue(&generator, depth: 0)
        _ = try? Theme(json: Data(text.utf8))
    }
}

@Test func randomThemeShapedJSONNeverCrashes() {
    var generator = SeededGenerator(state: 7)
    for _ in 0..<2000 {
        let tokens = randomValue(&generator, depth: 2)
        let options = randomValue(&generator, depth: 2)
        let fonts = randomValue(&generator, depth: 2)
        // Only half of the themes have a `style`: with a wrong one none would load.
        let style = Bool.random(using: &generator) ? "" : "\"style\": \(randomValue(&generator, depth: 2)),"
        let schema = Int.random(in: 1...2, using: &generator)
        let json = """
            {"schemaVersion": \(schema), \(style)
             "id": "fuzz", "name": "Fuzz", "version": "1", "appearances": ["light", "dark"],
             "tokens": {"light": \(tokens), "dark": \(tokens)}, "options": \(options), "fonts": \(fonts)}
            """
        if let theme = try? Theme(json: Data(json.utf8)) {
            // A theme that loads must always render.
            for appearance in theme.appearances {
                #expect(ThemeCSS.render(theme, appearance: appearance) != nil)
            }
        }
    }
}

@Test func mutatedBuiltInThemesNeverCrash() {
    var generator = SeededGenerator(state: 99)
    let sources = [BuiltInThemeSources.note62, BuiltInThemeSources.paper, BuiltInThemeSources.highContrast]
    for _ in 0..<1500 {
        var bytes = Array(sources.randomElement(using: &generator)!.utf8)
        for _ in 0..<Int.random(in: 1...6, using: &generator) where !bytes.isEmpty {
            let index = Int.random(in: 0..<bytes.count, using: &generator)
            switch Int.random(in: 0..<3, using: &generator) {
            case 0: bytes.remove(at: index)
            case 1: bytes[index] = UInt8.random(in: 0x20...0x7E, using: &generator)
            default: bytes.insert(UInt8.random(in: 0...255, using: &generator), at: index)
            }
        }
        _ = try? Theme(json: Data(bytes))
    }
}

@Test func randomBytesAndTruncationsNeverCrash() {
    var generator = SeededGenerator(state: 5)
    for _ in 0..<500 {
        let bytes = (0..<Int.random(in: 0...200, using: &generator)).map { _ in
            UInt8.random(in: 0...255, using: &generator)
        }
        _ = try? Theme(json: Data(bytes))
    }
    let source = Array(BuiltInThemeSources.note62.utf8)
    for length in stride(from: 0, to: source.count, by: 37) { _ = try? Theme(json: Data(source[0..<length])) }
}

@Test func deeplyNestedJSONIsRejectedWithoutCrashing() {
    for depth in [10, 100, 600, 5000] {
        let text = String(repeating: "[", count: depth) + String(repeating: "]", count: depth)
        #expect(throws: ThemeValidationError.self) { try Theme(json: Data(text.utf8)) }
        let objects = String(repeating: "{\"a\":", count: depth) + "1" + String(repeating: "}", count: depth)
        #expect(throws: ThemeValidationError.self) { try Theme(json: Data(objects.utf8)) }
    }
}

@Test func stressedColorMathStaysFinite() {
    var generator = SeededGenerator(state: 3)
    for _ in 0..<5000 {
        let first = RGBA(
            red: Double.random(in: 0...1, using: &generator), green: Double.random(in: 0...1, using: &generator),
            blue: Double.random(in: 0...1, using: &generator), alpha: Double.random(in: 0...1, using: &generator))
        let second = RGBA(
            red: Double.random(in: 0...1, using: &generator), green: Double.random(in: 0...1, using: &generator),
            blue: Double.random(in: 0...1, using: &generator))
        let mixed = first.mixed(with: second, amount: Double.random(in: 0...1, using: &generator))
        for component in [mixed.red, mixed.green, mixed.blue, mixed.alpha] {
            #expect(component.isFinite && (0...1).contains(component))
        }
    }
}
