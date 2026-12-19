#if canImport(NaturalLanguage)
import Foundation
import NaturalLanguage

/// The embedding model of the system (`NLContextualEmbedding`, Latin script: Czech, English, German, Slovak,
/// Polish and others). It runs in the process, needs no network and costs nothing. The vector of a text is the
/// mean of the vectors of some of its tokens (``samplesPerText``, spread over the text), scaled to unit length.
///
/// The model reads at most 256 tokens; the chunks of ``NoteChunker`` are cut to fit. The assets of the model
/// are part of the system on current releases; when they are not on the device ``init()`` returns nil and the
/// search stays full text: they are never downloaded from here (docs/17: nothing is fetched, nothing is sent).
///
/// What a call costs (measured, docs/17): the model always computes the whole window of 256 tokens, about 12 ms
/// however short the text is, and reading the vector of one token costs about 0.1 ms (each component comes as an
/// object). So ``embed(batch:)`` puts several short texts into one call (``packCharacters``) and every text gets
/// the mean of its own tokens, and only some tokens are read: both make a chunk several times cheaper, and the
/// search finds the same (`SemanticQualityTests`).
///
/// One instance of the model does one text at a time (it is not safe to call from several threads, and calling
/// it from several crashes), so the embedder keeps a few instances and a call uses a free one: calls from several
/// threads run side by side up to ``concurrency``. An instance is loaded when it is first needed.
public final class SystemTextEmbedder: TextEmbedder, @unchecked Sendable {
    public let modelID: String
    public let dimension: Int
    public let concurrency: Int
    public let batchSize = 32

    /// How many tokens of a text are read for its vector at most.
    static let samplesPerText = 16
    /// How many characters of texts go into one call of the model at most (about 220 tokens of Czech, so that
    /// the window of 256 tokens is not exceeded); a longer text goes alone.
    static let packCharacters = 560
    /// Put between texts in one call.
    static let separator = "\n\n"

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
    public init?(concurrency: Int = max(1, min(8, ProcessInfo.processInfo.activeProcessorCount - 2))) {
        guard let embedding = NLContextualEmbedding(script: .latin), embedding.hasAvailableAssets else {
            return nil
        }
        dimension = embedding.dimension
        // `packed`: the vectors are made as described above; the earlier vectors (the mean of all tokens of a
        // text alone) are made again.
        modelID = "apple.nl-contextual.latin.\(embedding.modelIdentifier).r\(embedding.revision).packed"
        self.concurrency = max(1, concurrency)
        free = [Instance(embedding)]
    }

    public func embed(_ text: String) throws -> [Float] {
        guard Self.hasText(text) else { throw EmbeddingError("no text") }
        guard let vector = try embed(batch: [text])[0] else {
            // The model cannot embed this text (symbols, emoji): not a failure of the search.
            throw EmbeddingError("the model cannot embed the text")
        }
        return vector
    }

    public func embed(batch texts: [String]) throws -> [[Float]?] {
        var results = [[Float]?](repeating: nil, count: texts.count)
        let instance = acquire()
        defer { release(instance) }
        if !instance.loaded {
            do {
                try instance.embedding.load()
            } catch {
                return results
            }
            instance.loaded = true
        }
        for group in Self.groups(texts) {
            let vectors = vectors(of: group.map { texts[$0] }, with: instance.embedding)
            for (position, vector) in zip(group, vectors) {
                // A text the model cut off in a full call, or that spoiled the call, gets a call of its own.
                results[position] =
                    vector ?? (group.count > 1 ? self.vectors(of: [texts[position]], with: instance.embedding)[0] : nil)
            }
        }
        return results
    }

    static func hasText(_ text: String) -> Bool { text.contains { $0.isLetter || $0.isNumber } }

    /// The positions of the texts that go into one call each; texts without letters or digits in none. The
    /// longest texts are placed first, each into the first call with room left (first fit decreasing), so that
    /// the calls are full; within a call the texts keep their order.
    static func groups(_ texts: [String]) -> [[Int]] {
        let separatorLength = separator.unicodeScalars.count
        let lengths = texts.map { $0.unicodeScalars.count }
        var groups: [(members: [Int], length: Int)] = []
        for position in texts.indices.filter({ hasText(texts[$0]) }).sorted(by: { lengths[$0] > lengths[$1] }) {
            let length = lengths[position]
            if let fit = groups.firstIndex(where: { $0.length + separatorLength + length <= packCharacters }) {
                groups[fit].members.append(position)
                groups[fit].length += separatorLength + length
            } else {
                groups.append(([position], length))
            }
        }
        return groups.map { $0.members.sorted() }
    }

    /// One call of the model for the texts together; nil for a text without vectors (cut off by the window).
    private func vectors(of texts: [String], with embedding: NLContextualEmbedding) -> [[Float]?] {
        let joined = texts.joined(separator: Self.separator)
        guard let result = try? embedding.embeddingResult(for: joined, language: nil) else {
            return [[Float]?](repeating: nil, count: texts.count)
        }
        var vectors: [[Float]?] = []
        // Offsets in Unicode scalars: a text that ends with CR and the separator do not become one character.
        let scalars = joined.unicodeScalars
        var start = joined.startIndex
        for (number, text) in texts.enumerated() {
            let length = text.unicodeScalars.count
            let end = scalars.index(start, offsetBy: length)
            var sum = [Float](repeating: 0, count: dimension)
            var seen = Set<String.Index>()
            var found = 0
            let samples = min(Self.samplesPerText, length)
            var position = start
            var offset = 0
            for sample in 0..<samples {
                // Evenly spread from the first character to the last.
                let target = samples == 1 ? 0 : sample * (length - 1) / (samples - 1)
                position = scalars.index(position, offsetBy: target - offset)
                offset = target
                guard let (vector, range) = result.tokenVector(at: position) else { continue }
                found += 1
                guard seen.insert(range.lowerBound).inserted else { continue }
                for index in 0..<min(vector.count, sum.count) { sum[index] += Float(vector[index]) }
            }
            // The window may cut off the last text of a call: most of it read is enough (as when a long text is
            // alone and the model reads what fits), less gets a call of its own.
            vectors.append(found > 0 && (2 * found >= samples || texts.count == 1) ? VectorMath.normalized(sum) : nil)
            if number < texts.count - 1 { start = scalars.index(end, offsetBy: Self.separator.unicodeScalars.count) }
        }
        return vectors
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
