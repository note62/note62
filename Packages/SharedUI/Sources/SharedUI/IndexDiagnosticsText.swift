import Foundation
import IndexKit

/// The texts of the "Index and disk" check (Settings › Diagnostics).
public enum IndexDiagnosticsText {
    static var indexNotReady: String {
        String(localized: "The index is not open yet. Try again when the vault has been indexed.")
    }

    /// Why a note is on one side only.
    public static func reason(_ reason: IndexComparison.Reason) -> String {
        switch reason {
        case .missing: String(localized: "Nothing is at this path any more.")
        case .otherSpelling(let path):
            String(localized: "The other side has the same name spelled differently: \(path)")
        case .ignored: String(localized: "The path is in an ignored folder or matches an ignore pattern.")
        case .symbolicLink:
            String(localized: "The file or one of its folders is a symbolic link, which is never followed.")
        case .notRegularFile: String(localized: "The path is a folder or a special file.")
        case .notReached:
            String(
                localized:
                    "The file is there, but the scan did not reach it (an unreadable folder or a folder seen twice).")
        case .notIndexed: String(localized: "Not indexed yet; the index is behind.")
        case .problem(let kind): problem(kind)
        }
    }

    private static func problem(_ kind: IndexIssue.Kind) -> String {
        switch kind {
        case .symbolicLink: String(localized: "Skipped by the index: a symbolic link.")
        case .unreadable: String(localized: "Skipped by the index: the file cannot be read.")
        case .notUTF8: String(localized: "Skipped by the index: the file is not valid UTF-8 text.")
        case .duplicateDirectory: String(localized: "Skipped by the index: the folder was reached under another path.")
        case .invalidFrontmatter: String(localized: "The note has invalid frontmatter.")
        }
    }
}
