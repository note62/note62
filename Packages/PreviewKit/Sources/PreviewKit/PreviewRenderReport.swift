/// Timings of one update (for the benchmark and diagnostics).
public struct PreviewRenderReport: Sendable, Equatable {
    public enum Transport: Sendable, Equatable {
        /// The whole text was sent.
        case text
        /// Only the change against the text the page held.
        case patch
    }

    /// `incremental` (a few blocks), `full` (all blocks), `whole` (one piece, raw HTML is not self-contained),
    /// `none` (nothing changed).
    public var mode: String
    public var transport: Transport
    /// From the call in Swift to the result of the page, in milliseconds.
    public var totalMs: Double
    /// Time spent in the page: text to DOM (`pageMs` = prepare + render + hydrate).
    public var pageMs: Double
    public var prepareMs: Double
    public var renderMs: Double
    public var hydrateMs: Double
    public var blocks: Int
    public var elements: Int
    /// Size of the re-parsed window in characters (incremental updates).
    public var windowCharacters: Int
}
