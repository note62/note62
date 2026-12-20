import Foundation

extension NoteServer {
    /// A calendar feed needs the text of the notes. A vault that is encrypted as a whole (the clients keep the key,
    /// docs/06) holds the header `n62-vault.json` in its root and encrypted files, so there is nothing to read the
    /// tasks from: the start is refused with a message instead of serving an empty calendar. The encrypted
    /// transport is not that case (the server holds the key, stores plain text and keeps the header outside of the
    /// vault).
    static func checkFeedVaults(_ configuration: ServerConfiguration) throws {
        for feed in configuration.feeds {
            let only = configuration.vaults.count == 1 ? configuration.vaults[0].name : nil
            guard let name = feed.vault ?? only, let entry = configuration.vaults.first(where: { $0.name == name })
            else { continue }
            let header = URL(fileURLWithPath: entry.path, isDirectory: true).appendingPathComponent("n62-vault.json")
            if FileManager.default.fileExists(atPath: header.path) {
                throw ConfigurationError(
                    "Feed '\(feed.name)' belongs to the vault '\(name)', which is encrypted as a whole "
                        + "(n62-vault.json in its root): the server cannot read its tasks. "
                        + "Remove the feed, or use the encrypted transport instead of the full encryption.")
            }
        }
    }
}

/// `note62d feeds token`: a new secret for the address of a calendar feed. It is only printed: the feed lives in the
/// configuration file, where the owner replaces the `token` of the feed (the old address stops working at the next
/// start of the server). Nothing is logged and nothing is written.
public enum FeedCommands {
    /// 32 random bytes from the system generator, as 64 hexadecimal digits (256 bits, URL safe).
    public static func newToken() -> String { SecretDigest.generate() }
}
