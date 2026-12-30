import Foundation

/// What the script of the Share extension read in a page shared from Safari (docs/10, #1560, `Web/clipper`). It ran in
/// the page, so everything in it is checked here once more.
public struct SharedPage: Equatable, Sendable {
    public var url: URL
    public var title: String
    public var selection: String?
    /// The article as Markdown; `nil`: the page has none, or it is too long for the memory of an extension.
    public var article: String?
    /// The beginning of the article as plain text, for the window.
    public var preview: String?

    /// The longest article (bytes of UTF-8).
    public static let maximumArticleSize = 1024 * 1024

    /// `results`: what the script handed over; `nil` without a web address.
    public init?(results: [String: Any]) {
        func text(_ key: String, limit: Int) -> String? {
            guard let value = results[key] as? String else { return nil }
            let text = String(value.prefix(limit)).trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : text
        }
        guard let address = results["url"] as? String, let url = URL(string: address), url.isWebAddress else {
            return nil
        }
        self.url = url
        title = (text("title", limit: 300) ?? "").split(whereSeparator: \.isWhitespace).joined(separator: " ")
        selection = text("selection", limit: 20_000)
        guard let markdown = results["markdown"] as? String, markdown.utf8.count <= Self.maximumArticleSize,
            markdown.contains(where: { !$0.isWhitespace })
        else { return }
        article = markdown
        preview = text("preview", limit: 2000) ?? String(markdown.prefix(2000))
    }
}
