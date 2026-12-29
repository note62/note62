#!/usr/bin/env swift
// Makes the symbols of the controls in Control Center (docs/10) from the Lucide icons of the app (ADR 0011). Lucide
// draws with strokes, a symbol is a filled shape, so the strokes become outlines; the shape stays the same.
//
//   swift scripts/make-control-symbols.swift          write the symbols
//   swift scripts/make-control-symbols.swift --check  verify that they match the icons
//
// Run it again after `scripts/import-lucide.py` changed one of the icons.

import CoreGraphics
import Foundation

let icons = ["square-pen", "list-todo"]
let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let source = root.appendingPathComponent("Packages/IconKit/Sources/IconKitUI/Icons")
let catalog = root.appendingPathComponent("Apps/Note62-iOS-Widgets/Controls.xcassets")

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

/// The path of the `d` attribute of an SVG path, with the commands Lucide uses.
func path(_ data: String) -> CGPath {
    let result = CGMutablePath()
    let scalars = Array(data)
    var (index, command, start, now) = (0, Character("M"), CGPoint.zero, CGPoint.zero)

    func skip() { while index < scalars.count, scalars[index] == " " || scalars[index] == "," { index += 1 } }
    /// `flag`: a flag of an arc is one digit, the next number may follow without a space.
    func number(flag: Bool = false) -> CGFloat {
        skip()
        var text = ""
        while index < scalars.count {
            let next = scalars[index]
            guard next.isNumber || (next == "." && !text.contains(".")) || (next == "-" && text.isEmpty) else { break }
            text.append(next)
            index += 1
            if flag { break }
        }
        guard let value = Double(text) else { fail("Not a number at \(index) of \(data)") }
        return CGFloat(value)
    }
    func point(_ relative: Bool) -> CGPoint {
        let (x, y) = (number(), number())
        return relative ? CGPoint(x: now.x + x, y: now.y + y) : CGPoint(x: x, y: y)
    }

    while true {
        skip()
        guard index < scalars.count else { return result }
        if scalars[index].isLetter {
            command = scalars[index]
            index += 1
        }
        let relative = command.isLowercase
        switch command.lowercased() {
        case "m":
            now = point(relative)
            start = now
            result.move(to: now)
            // More points after a move are lines.
            command = relative ? "l" : "L"
        case "l":
            now = point(relative)
            result.addLine(to: now)
        case "h":
            now.x = number() + (relative ? now.x : 0)
            result.addLine(to: now)
        case "v":
            now.y = number() + (relative ? now.y : 0)
            result.addLine(to: now)
        case "a":
            let radius = number()
            guard number() == radius else { fail("Only arcs of a circle are supported: \(data)") }
            _ = number()
            let (large, sweep) = (number(flag: true) == 1, number(flag: true) == 1)
            let end = point(relative)
            addArc(result, from: now, to: end, radius: radius, large: large, sweep: sweep)
            now = end
        case "z":
            result.closeSubpath()
            now = start
        default: fail("Unknown command \(command) in \(data)")
        }
    }
}

func addArc(_ path: CGMutablePath, from: CGPoint, to: CGPoint, radius: CGFloat, large: Bool, sweep: Bool) {
    let (dx, dy) = (to.x - from.x, to.y - from.y)
    let half = hypot(dx, dy) / 2
    let radius = max(radius, half)
    let height = (radius * radius - half * half).squareRoot() * (large == sweep ? -1 : 1)
    let center = CGPoint(
        x: (from.x + to.x) / 2 - height * dy / (2 * half), y: (from.y + to.y) / 2 + height * dx / (2 * half))
    path.addArc(
        center: center, radius: radius, startAngle: atan2(from.y - center.y, from.x - center.x),
        endAngle: atan2(to.y - center.y, to.x - center.x), clockwise: !sweep)
}

func attributes(_ element: XMLElement, _ names: [String]) -> [CGFloat] {
    names.map { name in
        guard let text = element.attribute(forName: name)?.stringValue, let value = Double(text) else {
            fail("Missing \(name)")
        }
        return CGFloat(value)
    }
}

/// The filled outline of an icon, in its 24 x 24 square.
func outline(_ icon: String) throws -> CGPath {
    let document = try XMLDocument(contentsOf: source.appendingPathComponent(icon + ".svg"))
    let strokes = CGMutablePath()
    for case let element as XMLElement in document.rootElement()?.children ?? [] {
        switch element.name {
        case "path": strokes.addPath(path(element.attribute(forName: "d")?.stringValue ?? ""))
        case "rect":
            let values = attributes(element, ["x", "y", "width", "height", "rx"])
            strokes.addRoundedRect(
                in: CGRect(x: values[0], y: values[1], width: values[2], height: values[3]), cornerWidth: values[4],
                cornerHeight: values[4])
        default: fail("Unknown element \(element.name ?? "") in \(icon)")
        }
    }
    return strokes.copy(strokingWithWidth: 2, lineCap: .round, lineJoin: .round, miterLimit: 4)
        .normalized(using: .winding)
}

func svg(_ path: CGPath) -> String {
    func text(_ point: CGPoint) -> String { String(format: "%.3f %.3f", point.x, point.y) }
    var parts: [String] = []
    path.applyWithBlock { element in
        let points = element.pointee.points
        switch element.pointee.type {
        case .moveToPoint: parts.append("M" + text(points[0]))
        case .addLineToPoint: parts.append("L" + text(points[0]))
        case .addQuadCurveToPoint: parts.append("Q" + text(points[0]) + " " + text(points[1]))
        case .addCurveToPoint:
            parts.append("C" + text(points[0]) + " " + text(points[1]) + " " + text(points[2]))
        case .closeSubpath: parts.append("Z")
        @unknown default: fail("Unknown path element")
        }
    }
    return parts.joined()
}

/// The template of a custom symbol with one variant, Regular-M. The baseline and the cap height are those of the
/// templates the SF Symbols app exports; the square of the icon is centered between them.
func symbol(_ icon: String) throws -> String {
    let (baseline, capline) = (1126.0, 1055.541)
    let size = 100.0
    let left = 1400.0
    var transform = CGAffineTransform(translationX: left, y: (baseline + capline) / 2 - size / 2)
        .scaledBy(x: size / 24, y: size / 24)
    guard let shape = try outline(icon).copy(using: &transform) else { fail("No outline of \(icon)") }
    func guide(_ id: String, _ x1: Double, _ y1: Double, _ x2: Double, _ y2: Double) -> String {
        "  <line id=\"\(id)\" style=\"fill:none;stroke:#27AAE1;stroke-width:0.5;\" "
            + "x1=\"\(x1)\" y1=\"\(y1)\" x2=\"\(x2)\" y2=\"\(y2)\"/>\n"
    }
    // The compiler of the asset catalog wants the lines of all three scales, also with one variant.
    let lines = [("S", -430.0), ("M", 0), ("L", 430)].map { scale, offset in
        guide("Baseline-" + scale, 263, baseline + offset, 3036, baseline + offset)
            + guide("Capline-" + scale, 263, capline + offset, 3036, capline + offset)
    }.joined()
    return """
        <?xml version="1.0" encoding="UTF-8"?>
        <!-- Made by scripts/make-control-symbols.swift from the Lucide icon \(icon). -->
        <svg version="1.1" xmlns="http://www.w3.org/2000/svg" width="3300" height="2200">
         <g id="Notes">
          <text id="template-version" x="3036" y="1933">Template v.3.0</text>
         </g>
         <g id="Guides">
        \(lines)\
        \(guide("left-margin-Regular-M", left, 1030, left, 1150))\
        \(guide("right-margin-Regular-M", left + size, 1030, left + size, 1150)) </g>
         <g id="Symbols">
          <g id="Regular-M">
           <path d="\(svg(shape))"/>
          </g>
         </g>
        </svg>

        """
}

let info = "\"info\" : {\n    \"author\" : \"xcode\",\n    \"version\" : 1\n  }"
var files: [String: String] = ["Contents.json": "{\n  \(info)\n}\n"]
for icon in icons {
    let folder = icon + ".symbolset/"
    files[folder + icon + ".svg"] = try symbol(icon)
    files[folder + "Contents.json"] =
        "{\n  \(info),\n  \"symbols\" : [\n    {\n      \"filename\" : \"\(icon).svg\",\n"
        + "      \"idiom\" : \"universal\"\n    }\n  ]\n}\n"
}
for (name, text) in files.sorted(by: { $0.key < $1.key }) {
    let url = catalog.appendingPathComponent(name)
    if CommandLine.arguments.contains("--check") {
        guard (try? String(contentsOf: url, encoding: .utf8)) == text else {
            fail("\(name) does not match its icon: run swift scripts/make-control-symbols.swift")
        }
    } else {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }
}
print("\(icons.count) symbols")
