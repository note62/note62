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
///
/// One instance of the model does one text at a time (it is not safe to call from several threads, and calling
/// it from several crashes), and a text takes tens of milliseconds, so the embedder keeps a few instances and
/// ``embed(_:)`` uses a free one: calls from several threads run side by side up to ``concurrency`` (measured,
/// docs/17). An instance is loaded when it is first needed.
public final class SystemTextEmbedder: TextEmbedder, @unchecked Sendable {
    public let modelID: String
    public let dimension: Int
    public let concurrency: Int

    private final class Instance {
        let embedding: NLContextualEmbedding
        var loaded = false

        init(_ embedding: NLContextualEmbedding) {
            self.embedding = embedding
        }
    }

    /// Guards the instances below: the free ones, and how many exist.
    private let condition = NSCondition()
    private var free: [Instance]
    private var created = 1

    /// nil when the model or its assets are not on this device.
    ///
    /// - Parameter concurrency: how many instances may exist at once; the default leaves two cores to the rest of
    ///   the system (and the application stays fluid while the vault is processed), at most six.
    public init?(concurrency: Int = max(1, min(6, ProcessInfo.processInfo.activeProcessorCount - 2))) {
        guard let embedding = NLContextualEmbedding(script: .latin), embedding.hasAvailableAssets else {
            return nil
        }
        dimension = embedding.dimension
        modelID = "apple.nl-contextual.latin.\(embedding.modelIdentifier).r\(embedding.revision)"
        self.concurrency = max(1, concurrency)
        free = [Instance(embedding)]
    }

    public func embed(_ text: String) throws -> [Float] {
        guard text.contains(where: { $0.isLetter || $0.isNumber }) else { throw EmbeddingError("no text") }
        let instance = acquire()
        defer { release(instance) }
        if !instance.loaded {
            try instance.embedding.load()
            instance.loaded = true
        }
        let result: NLContextualEmbeddingResult
        do {
            result = try instance.embedding.embeddingResult(for: text, language: nil)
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

    /// A free instance; a new one while there are fewer than ``concurrency``, else waits for one to be given back.
    private func acquire() -> Instance {
        condition.lock()
        defer { condition.unlock() }
        while true {
            if let instance = free.popLast() { return instance }
            if created < concurrency, let embedding = NLContextualEmbedding(script: .latin) {
                created += 1
                return Instance(embedding)
            }
            if created < concurrency { created = concurrency }  // no more instances can be made: use those there are
            condition.wait()
        }
    }

    private func release(_ instance: Instance) {
        condition.lock()
        free.append(instance)
        condition.unlock()
        condition.signal()
    }
}
#endif
