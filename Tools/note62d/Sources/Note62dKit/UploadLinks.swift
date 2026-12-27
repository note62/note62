import Foundation
import MCPKit

/// What one upload link allows (docs/13, "Nahrávací odkaz"): one file, to one place, on behalf of one token. A later
/// kind of key (the upload key of services) only has to make a grant; receiving and storing stay the same.
struct UploadGrant: Sendable {
    var vault: String
    var token: String
    /// The stored secret of the token, so that a link ends when the token is revoked or its secret changes.
    var secret: String
    var slot: AttachmentSlot
    var size: Int?
    var sha256: String?
    var expires: Date
}

/// The open upload links of the server, in memory: a restart ends them. Only the digest of a key is kept.
actor UploadLinks {
    enum Claim: Sendable {
        /// No such link: never made, used or expired. The caller must not tell them apart.
        case unknown
        /// Another upload with this link is running.
        case busy(UploadGrant)
        /// Too many bytes are on their way at the moment.
        case full(UploadGrant)
        case granted(UploadGrant)
    }

    private struct Entry {
        var grant: UploadGrant
        /// The bytes reserved while an upload runs.
        var reserved: Int?
    }

    let limits: UploadConfiguration
    private let clock: @Sendable () -> Date
    private var entries: [String: Entry] = [:]
    /// The bytes of the running uploads of upload keys.
    private var keyed: [UUID: Int] = [:]

    init(limits: UploadConfiguration, clock: @escaping @Sendable () -> Date = { Date() }) {
        self.limits = limits
        self.clock = clock
    }

    func expiry() -> Date { clock().addingTimeInterval(UploadConfiguration.lifetime) }

    /// The new key, or nil when too many links are open.
    func add(_ grant: UploadGrant) -> String? {
        purge()
        guard entries.count < limits.maxOpenLinks else { return nil }
        let key = SecretDigest.generate()
        entries[SecretDigest.digest(of: key)] = Entry(grant: grant)
        return key
    }

    func isOpen(_ key: String, vault: String) -> Bool {
        purge()
        return entries[SecretDigest.digest(of: key)]?.grant.vault == vault
    }

    /// Takes the link for one upload; end it with ``release(_:)`` (failed) or ``consume(_:)``.
    func claim(_ key: String, vault: String) -> Claim {
        purge()
        let digest = SecretDigest.digest(of: key)
        guard var entry = entries[digest], entry.grant.vault == vault else { return .unknown }
        guard entry.reserved == nil else { return .busy(entry.grant) }
        let wanted = entry.grant.size ?? limits.maxBytes
        guard wanted <= limits.maxPendingBytes - pending else { return .full(entry.grant) }
        entry.reserved = wanted
        entries[digest] = entry
        return .granted(entry.grant)
    }

    private var pending: Int {
        entries.values.reduce(0) { $0 + ($1.reserved ?? 0) } + keyed.values.reduce(0, +)
    }

    /// Room for an upload without a link; nil when too many bytes are on their way. End it with ``free(_:)``.
    func reserve(_ bytes: Int) -> UUID? {
        guard bytes <= limits.maxPendingBytes - pending else { return nil }
        let id = UUID()
        keyed[id] = bytes
        return id
    }

    func free(_ id: UUID) { keyed[id] = nil }

    /// The upload failed: the link may be used again until it expires.
    func release(_ key: String) {
        entries[SecretDigest.digest(of: key)]?.reserved = nil
    }

    /// The link is spent (a file was stored, or its token is gone).
    func consume(_ key: String) {
        entries[SecretDigest.digest(of: key)] = nil
    }

    /// Forgets expired links; one whose upload runs stays until it ends.
    private func purge() {
        let now = clock()
        entries = entries.filter { $0.value.reserved != nil || $0.value.grant.expires > now }
    }
}
