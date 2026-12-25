import Foundation
import VaultKit

// The copy beside the note that keeps typed text the note itself cannot take.

extension OpenNote {
    /// Writes the text of the editor to `Name (local copy).md` (a number is added when it exists); a diagram file keeps
    /// its extension (`flow (local copy).puml`), so the copy is a diagram too. A locked note
    /// (or a diagram file that was encrypted) gets `Name (local copy).md.n62lock`, encrypted, never a readable copy.
    /// A plain note whose file was locked elsewhere meanwhile (a `.n62lock` twin exists) or that is being locked
    /// right now gets an encrypted copy too; without a key to encrypt with nothing is written and the text stays
    /// in the editor.
    private func saveLocalCopy() -> LocalCopy? {
        var suffix = Self.lockedSuffix(of: path)
        var writer = copyWriter
        if suffix.isEmpty, hasLockedTwin {
            guard let encrypting = lockedCopy?() else { return nil }
            (writer, suffix) = (encrypting, Vault.lockedSuffix)
        }
        guard let writer else { return nil }
        let original = String(path.dropLast(Self.lockedSuffix(of: path).count))
        let stem = (original as NSString).deletingPathExtension
        let fileExtension = !isPlainText ? "md" : (original as NSString).pathExtension
        let text = normalizedText(editor.text)
        for number in 1..<100 {
            let copy = stem + (number == 1 ? " (local copy)" : " (local copy \(number))") + "." + fileExtension + suffix
            do {
                try writer(text, copy)
                return LocalCopy(path: copy, text: text, bytes: bytes(at: copy))
            } catch VaultError.alreadyExists {
                continue
            } catch {
                return nil
            }
        }
        return nil
    }

    /// A copy of the typed text beside the note, with the bytes it was written with.
    struct LocalCopy {
        let path: String
        let text: String
        let bytes: Data?
    }

    private func bytes(at path: String) -> Data? {
        (try? vault.url(for: path)).flatMap { try? Data(contentsOf: $0) }
    }

    /// Whether the text of the editor is in a copy beside the note: the one that is there already, else a new one.
    func keepLocalCopy() -> Bool {
        if let kept = quitCopy, kept.text == normalizedText(editor.text), bytes(at: kept.path) == kept.bytes {
            return true
        }
        removeQuitCopy()
        quitCopy = saveLocalCopy()
        return quitCopy != nil
    }

    /// The app stays open, or the note was saved after all: the copy made for the quit goes, unless somebody changed it.
    func removeQuitCopy() {
        guard let kept = quitCopy else { return }
        quitCopy = nil
        guard let bytes = kept.bytes, self.bytes(at: kept.path) == bytes, let url = try? vault.url(for: kept.path)
        else { return }
        try? FileManager.default.removeItem(at: url)
    }

    /// The plain note has a locked file beside it now (another device or session locked it), or is being locked:
    /// its text must never be written as a readable file again.
    var hasLockedTwin: Bool {
        // A diagram file has one too when its note was protected and the file was encrypted as its attachment.
        // A note being locked now gets its twin in a moment: its text must not be left in a readable copy either.
        if vault.lockGate.isLocking(path) { return true }
        guard let twin = try? vault.url(for: path + Vault.lockedSuffix) else { return false }
        var info = stat()
        return lstat(twin.path, &info) == 0
    }
}
