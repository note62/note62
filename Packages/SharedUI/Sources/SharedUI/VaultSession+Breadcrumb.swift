import VaultKit

extension VaultSession {
    /// Folders above the open note and the note itself, for the breadcrumb: `(name, path)` pairs.
    public var breadcrumb: [(name: String, path: String)] {
        guard let path = openNotePath else { return [] }
        var result: [(String, String)] = []
        var current = ""
        for component in VaultPath.components(path) {
            current = VaultPath.join(current, component)
            result.append((component, current))
        }
        return result
    }
}
