import Testing

@testable import SharedUI

@Suite struct FavoritesSectionContentTests {
    @Test func isHiddenWithoutFavoritesAndProblems() {
        #expect(FavoritesSectionContent(paths: [], problem: nil) == .hidden)
    }

    @Test func showsTheFavorites() {
        #expect(
            FavoritesSectionContent(paths: ["A.md"], problem: nil) == .list(paths: ["A.md"], writeFailed: false))
    }

    @Test func tellsThatTheListCannotBeRead() {
        #expect(FavoritesSectionContent(paths: [], problem: .unreadable("x")) == .unreadable)
    }

    @Test func tellsThatTheListCouldNotBeSavedAlsoWhenItIsEmpty() {
        #expect(FavoritesSectionContent(paths: [], problem: .writeFailed("x")) == .list(paths: [], writeFailed: true))
    }

    @Test func searchesATagAsTheMac() {
        let query = SearchQuery(TagSearch.query(for: "home/garden"))
        #expect(query.tags == ["home/garden"])
    }
}

@MainActor
@Suite struct FavoritesMovingTests {
    private func session(_ folder: TempFolder) async throws -> VaultSession {
        for name in ["A.md", "B.md", "C.md"] { try folder.write(name, "") }
        let session = try await makeIndexedSession(folder)
        for name in ["A.md", "B.md", "C.md"] { session.setFavorite(name, true) }
        return session
    }

    @Test func movesARowAsOnMoveSays() async throws {
        let folder = try TempFolder()
        let session = try await session(folder)
        session.moveFavorite(in: session.favoritePaths, from: 0, to: 3)
        #expect(session.favoritePaths == ["B.md", "C.md", "A.md"])
        session.moveFavorite(in: session.favoritePaths, from: 2, to: 0)
        #expect(session.favoritePaths == ["A.md", "B.md", "C.md"])
        // Down by one row.
        session.moveFavorite(in: session.favoritePaths, from: 0, to: 2)
        #expect(session.favoritePaths == ["B.md", "A.md", "C.md"])
        await session.waitForFavoritesWrite()
        session.stop()
    }

    @Test func keepsTheOrderForAMoveOntoItselfOrOutOfRange() async throws {
        let folder = try TempFolder()
        let session = try await session(folder)
        session.moveFavorite(in: session.favoritePaths, from: 1, to: 1)
        session.moveFavorite(in: session.favoritePaths, from: 1, to: 2)
        session.moveFavorite(in: session.favoritePaths, from: 0, to: -1)
        session.moveFavorite(in: session.favoritePaths, from: 2, to: 4)
        session.moveFavorite(in: session.favoritePaths, from: 3, to: 0)
        #expect(session.favoritePaths == ["A.md", "B.md", "C.md"])
        await session.waitForFavoritesWrite()
        session.stop()
    }
}
