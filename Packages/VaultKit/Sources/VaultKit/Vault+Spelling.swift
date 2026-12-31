import Foundation

extension Vault {
    /// `path` as the disk spells it. The two Unicode forms of a name (`é` as one code point or as `e` with a combining
    /// accent) are one name for people and for macOS, but two names on a volume like the ones of Linux: a path typed in
    /// one form does not open a file stored in the other, and would make a second one beside it.
    ///
    /// Folder by folder: the exact spelling when it is there, else the item whose name differs only in the Unicode form.
    /// A name in another letter case is not taken for it. From the first name that is not in the vault (or that is no
    /// folder, a symbolic link included) on, the path stays as given.
    public func existingSpelling(of path: String) -> String {
        let parts = VaultPath.components(path)
        var folder = rootURL.path
        var spelled: [String] = []
        for (index, part) in parts.enumerated() {
            guard part != ".", part != ".." else { return path }
            let name = Self.existingName(part, inFolder: folder)
            spelled.append(name)
            folder += "/" + name
            guard FileKind.of(path: folder) == .directory else {
                spelled += parts[(index + 1)...]
                break
            }
        }
        return spelled.joined(separator: "/")
    }

    private static func existingName(_ name: String, inFolder folder: String) -> String {
        // The common name is ASCII and there: no folder is listed for it. One that is not there may still have another
        // form (the Kelvin sign U+212A is a form of `K`).
        if name.utf8.allSatisfy({ $0 < 0x80 }), FileKind.of(path: folder + "/" + name) != .missing { return name }
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder) else { return name }
        // Code point by code point: `==` of `String` takes both forms for the same.
        if names.contains(where: { $0.unicodeScalars.elementsEqual(name.unicodeScalars) }) { return name }
        let wanted = VaultPath.normalized(name)
        // Several other forms can only be there on a volume that tells them apart: always the same one is taken.
        return names.filter { VaultPath.normalized($0).unicodeScalars.elementsEqual(wanted.unicodeScalars) }
            .min { $0.unicodeScalars.lexicographicallyPrecedes($1.unicodeScalars) } ?? name
    }
}
