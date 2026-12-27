import Foundation

/// The limits of uploading files (docs/13, "Nahrávací odkaz").
public struct UploadConfiguration: Sendable, Equatable {
    /// How long a link works, in seconds.
    static let lifetime: TimeInterval = 30 * 60

    public var maxBytes = 50 * 1_048_576
    public var maxOpenLinks = 20
    /// Uploads (and, counted apart, new links) one token may start in a minute; 0 = no limit.
    public var perMinute = 30
    /// The most bytes all uploads that run at the same time may have together.
    public var maxPendingBytes = 200 * 1_048_576
}

extension ServerConfiguration {
    /// The `[uploads]` section.
    static func applyUploads(file: [String: TOMLValue], to result: inout ServerConfiguration) throws {
        let uploads = try section("uploads", in: file)
        try reject(
            unknown: uploads, allowed: ["max_bytes", "max_open_links", "per_minute", "max_pending_bytes"],
            in: "[uploads]")
        var limits = result.uploads
        limits.maxBytes = try int("max_bytes", in: uploads, "[uploads]") ?? limits.maxBytes
        limits.maxOpenLinks = try int("max_open_links", in: uploads, "[uploads]") ?? limits.maxOpenLinks
        limits.perMinute = try int("per_minute", in: uploads, "[uploads]") ?? limits.perMinute
        limits.maxPendingBytes = try int("max_pending_bytes", in: uploads, "[uploads]") ?? limits.maxPendingBytes
        guard limits.maxBytes >= 1, limits.maxPendingBytes >= limits.maxBytes else {
            throw ConfigurationError("[uploads] max_bytes must be positive and at most max_pending_bytes.")
        }
        guard (1...1000).contains(limits.maxOpenLinks), (0...100_000).contains(limits.perMinute) else {
            throw ConfigurationError("[uploads] max_open_links must be 1 to 1000 and per_minute 0 to 100000.")
        }
        result.uploads = limits
    }
}
