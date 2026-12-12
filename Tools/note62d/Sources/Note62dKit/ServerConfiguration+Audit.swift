import Foundation

extension ServerConfiguration {
    /// The `[audit]` section (and `NOTE62D_AUDIT_MAX_BYTES`): when the audit log rotates and how many old files stay.
    static func applyAudit(
        file: [String: TOMLValue], maxBytes environment: String?, to result: inout ServerConfiguration
    ) throws {
        let audit = try section("audit", in: file)
        try reject(unknown: audit, allowed: ["max_bytes", "keep"], in: "[audit]")
        if let text = environment {
            guard let number = Int(text) else { throw ConfigurationError("NOTE62D_AUDIT_MAX_BYTES must be a number.") }
            result.auditMaxBytes = number
        } else if let number = try int("max_bytes", in: audit, "[audit]") {
            result.auditMaxBytes = number
        }
        result.auditKeep = try int("keep", in: audit, "[audit]") ?? result.auditKeep
        guard result.auditMaxBytes >= 4096 else { throw ConfigurationError("[audit] max_bytes must be at least 4096.") }
        guard (1...100).contains(result.auditKeep) else { throw ConfigurationError("[audit] keep must be 1 to 100.") }
    }

    /// `read`, `write`, or `propose` (a write token whose changes only become proposals in the inbox).
    static func parsePermission(_ text: String, _ name: String) throws -> (Permission, AccessToken.WriteMode) {
        if text == "propose" { return (.write, .proposals) }
        guard let permission = Permission(rawValue: text) else {
            throw ConfigurationError("Token '\(name)': permission must be read, write or propose, not '\(text)'.")
        }
        return (permission, .direct)
    }
}
