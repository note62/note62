import Foundation

/// File names and limits of protected attachments (docs/16): `photo.jpg` is stored as `photo.jpg.n62lock`, in the
/// same container as a locked note. The links in a note keep the plain name (`![[photo.jpg]]`), so protecting and
/// unprotecting a note never has to rewrite its text.
public enum LockedAttachment {
    private static let suffix = "." + LockedFile.pathExtension
    private static let noteSuffix = ".md" + suffix

    /// The biggest attachment that is encrypted (bytes). The container is one authenticated block, so the whole
    /// content is in memory while it is encrypted or opened (several copies of it: plain bytes, cipher text, Base64);
    /// 50 MiB (the size docs/05 warns about) keeps that bounded. Bigger files are refused with a clear message
    /// instead of being stored readable.
    public static let maximumPlainSize = 50 * 1024 * 1024

    /// True for `photo.jpg.n62lock`. A locked note (`Note.md.n62lock`) is not an attachment.
    public static func isProtected(_ name: String) -> Bool {
        let lowered = name.lowercased()
        return lowered.hasSuffix(suffix) && name.count > suffix.count && !lowered.hasSuffix(noteSuffix)
    }

    /// `photo.jpg.n62lock` gives `photo.jpg`; `nil` for any other name.
    public static func plainName(of name: String) -> String? {
        isProtected(name) ? String(name.dropLast(suffix.count)) : nil
    }

    /// The name under which a plain attachment is stored once it is protected.
    public static func protectedName(for name: String) -> String { name + suffix }

    /// The same for a vault path (the folders are kept).
    public static func plainPath(of path: String) -> String? {
        guard let name = path.split(separator: "/").last, isProtected(String(name)) else { return nil }
        return String(path.dropLast(suffix.count))
    }
}
