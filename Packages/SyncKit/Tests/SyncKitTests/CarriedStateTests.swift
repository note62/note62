import Foundation
import Testing

@testable import SyncKit

/// Which recorded states survive the wrapping of a store in the encryption layer (ADR 0008, point 7).
struct CarriedStateTests {
    @Test func theStateOfAStoreCarriesOverToTheSameStoreBehindTheEncryptionLayer() {
        let store = "https://example.test/dav/"
        #expect(SyncEngine.carriesOver(from: store, to: store + "#n62enc:vault1"))
    }

    @Test func nothingElseCarriesOver() {
        let store = "https://example.test/dav/"
        // Another vault in the same place, the other direction, another store, the same store.
        #expect(!SyncEngine.carriesOver(from: store + "#n62enc:vault1", to: store + "#n62enc:vault2"))
        #expect(!SyncEngine.carriesOver(from: store + "#n62enc:vault1", to: store))
        #expect(!SyncEngine.carriesOver(from: store, to: "https://other.test/dav/#n62enc:vault1"))
        #expect(!SyncEngine.carriesOver(from: store, to: store))
        #expect(!SyncEngine.carriesOver(from: store, to: store + "x#n62enc:vault1"))
    }
}
