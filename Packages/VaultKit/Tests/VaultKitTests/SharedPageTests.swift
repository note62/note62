import Foundation
import Testing

@testable import VaultKit

/// What the script handed over from a page (#1560). The pages are made up.
@Suite struct SharedPageTests {
    private let address = "https://example.com/garden"

    @Test func aPageWithAnArticle() throws {
        let page = try #require(
            SharedPage(results: [
                "url": address, "title": " Growing\n tomatoes ", "selection": " Water them ", "markdown": "## Soil",
                "preview": "Soil",
            ]))
        #expect(page.url.absoluteString == address)
        #expect(page.title == "Growing tomatoes")
        #expect(page.selection == "Water them")
        #expect(page.article == "## Soil")
        #expect(page.preview == "Soil")
    }

    @Test func aPageWithoutAnArticleIsOnlyALink() throws {
        let page = try #require(
            SharedPage(results: ["url": address, "title": "Home", "markdown": " \n", "preview": "x"]))
        #expect(page.article == nil)
        #expect(page.preview == nil)
        #expect(page.selection == nil)
    }

    @Test(arguments: ["file:///etc/hosts", "javascript:alert(1)", "about:blank", ""])
    func onlyAWebAddressIsAPage(address: String) {
        #expect(SharedPage(results: ["url": address, "title": "A"]) == nil)
    }

    @Test func valuesOfAnotherTypeAreLeftOut() throws {
        let page = try #require(SharedPage(results: ["url": address, "title": 5, "selection": ["a"], "markdown": 1.5]))
        #expect(page.title.isEmpty)
        #expect(page.selection == nil)
        #expect(page.article == nil)
        #expect(SharedPage(results: ["url": 1]) == nil)
    }

    @Test func thePageCannotGoOverTheLimits() throws {
        let long = String(repeating: "a", count: SharedPage.maximumArticleSize + 1)
        let page = try #require(
            SharedPage(results: ["url": address, "title": long, "selection": long, "markdown": long]))
        #expect(page.article == nil)
        #expect(page.title.count == 300)
        #expect(page.selection?.count == 20_000)
        let fits = try #require(
            SharedPage(results: ["url": address, "markdown": String(long.dropLast()), "preview": long]))
        #expect(fits.article != nil)
        #expect(fits.preview?.count == 2000)
    }
}
