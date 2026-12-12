#if canImport(NaturalLanguage)
import Foundation
import NaturalLanguage

/// The embedding model of the system (`NLContextualEmbedding`, Latin script: Czech, English, German, Slovak,
/// Polish and others). It runs in the process, needs no network and costs nothing. The vector of a text is the
/// mean of the vectors of its tokens, scaled to unit length.
///
/// The model reads at most 256 tokens; the chunks of ``NoteChunker`` are cut to fit. The assets of the model
/// are part of the system on current releases; when they are not on the device ``init()`` returns nil and the
/// search stays full text: they are never downloaded from here (docs/17: nothing is fetched, nothing is sent).
public final class SystemTextEmbedder: TextEmbedder, @unchecked Sendable {
    public let modelID: String
    public let dimension: Int
    private let embedding: NLContextualEmbedding
    /// The model is not documented as safe to call from several threads.
    private let lock = NSLock()
    private var loaded = false

    /// nil when the model or its assets are not on this device.
    public init?() {
        guard let embedding = NLContextualEmbedding(script: .latin), embedding.hasAvailableAssets else {
            return nil
        }
        self.embedding = embedding
        dimension = embedding.dimension
        modelID = "apple.nl-contextual.latin.\(embedding.modelIdentifier).r\(embedding.revision)"
    }

    public func embed(_ text: String) throws -> [Float] {
        lock.lock()
        defer { lock.unlock() }
        if !loaded {
            try embedding.load()
            loaded = true
        }
        guard text.contains(where: { $0.isLetter || $0.isNumber }) else { throw EmbeddingError("no text") }
        let result: NLContextualEmbeddingResult
        do {
            result = try embedding.embeddingResult(for: text, language: nil)
        } catch {
            // The model cannot embed this text (symbols, emoji): not a failure of the search.
            throw EmbeddingError("the model cannot embed the text: \(error.localizedDescription)")
        }
        var sum = [Float](repeating: 0, count: dimension)
        var count = 0
        result.enumerateTokenVectors(in: text.startIndex..<text.endIndex) { vector, _ in
            for index in 0..<min(vector.count, sum.count) { sum[index] += Float(vector[index]) }
            count += 1
            return true
        }
        guard count > 0 else { throw EmbeddingError("the model returned no vectors") }
        return VectorMath.normalized(sum.map { $0 / Float(count) })
    }
}
#endif
