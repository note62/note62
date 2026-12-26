import GRDB

extension VaultIndex {
    /// How many notes the vault holds (the status line of the iPhone).
    public func noteCount() async throws -> Int {
        try await read { db in try Int.fetchOne(db, sql: "SELECT count(*) FROM notes") ?? 0 }
    }
}
