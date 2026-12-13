import Foundation

/// The C4-PlantUML library that the app carries (docs/11, licence MIT, `Resources/plantuml-c4/LICENSE`). The files are
/// the official ones of the pinned tag, unchanged. Nothing is fetched at run time: `!include <C4/C4_Container>` and the
/// well-known `raw.githubusercontent.com` addresses of the library are answered from here.
enum PlantUMLIncludeLibrary {
    /// The tag of `plantuml-stdlib/C4-PlantUML` the files come from.
    static let c4Version = "v2.14.0"

    /// The files of the library, without the `.puml` extension.
    static let c4Files = [
        "C4", "C4_Component", "C4_Container", "C4_Context", "C4_Deployment", "C4_Dynamic", "C4_Sequence",
    ]

    /// The address prefix of the library on GitHub; the rest is `<branch or tag>/<file>.puml`.
    static let c4RawPrefix = "https://raw.githubusercontent.com/plantuml-stdlib/C4-PlantUML/"

    /// Read once, on first use (the files are 130 kB together).
    private static let sources: [String: String] = {
        guard let folder = Bundle.module.resourceURL?.appendingPathComponent("plantuml-c4") else { return [:] }
        var found: [String: String] = [:]
        for name in c4Files {
            let url = folder.appendingPathComponent(name + ".puml")
            if let data = try? Data(contentsOf: url), let text = String(data: data, encoding: .utf8) {
                found[name] = text
            }
        }
        return found
    }()

    /// The text of a file of the library (`name` without the extension), `nil` when it is not part of it.
    static func source(of name: String) -> String? { sources[name] }

    /// The name of the library file (without the extension) that a file name stands for (`C4_Container`,
    /// `C4_Container.puml`, `./C4_Container.puml`), `nil` when the library has no such file.
    static func fileName(from reference: String) -> String? {
        var name = reference
        if name.hasPrefix("./") { name.removeFirst(2) }
        if name.hasSuffix(".puml") { name.removeLast(5) }
        return c4Files.contains(name) ? name : nil
    }

    /// The file of the library that an `https://raw.githubusercontent.com/plantuml-stdlib/C4-PlantUML/<ref>/<file>.puml`
    /// address stands for. Whatever branch or tag the address names, the pinned copy answers it.
    static func fileName(fromAddress address: String) -> String? {
        guard address.hasPrefix(c4RawPrefix) else { return nil }
        let rest = address.dropFirst(c4RawPrefix.count).split(separator: "/", omittingEmptySubsequences: false)
        guard rest.count == 2, !rest[0].isEmpty, rest[1].hasSuffix(".puml") else { return nil }
        return fileName(from: String(rest[1]))
    }
}
