import Foundation

#if canImport(Accelerate)
    import Accelerate
#endif

/// Turns text into a vector whose distance says how close the meanings are (docs/17, "Sémantické hledání").
///
/// The index only stores and compares what an embedder returns. Vectors of two models cannot be compared, so the
/// index remembers ``modelID`` and drops all vectors when it changes. The Apple platforms bring
/// ``SystemTextEmbedder``; a host without a model (the Linux `note62d`) has none, and the search then falls back
/// to the full text. Tests use a deterministic fake.
public protocol TextEmbedder: Sendable {
    /// Identifies the model and its version (`apple.nl-contextual.<model>.<revision>`). A different value means
    /// the vectors in the index are stale.
    var modelID: String { get }
    /// The number of components of every vector.
    var dimension: Int { get }
    /// A vector of unit length (so that the dot product of two vectors is their cosine). Called from background
    /// tasks and for a query; it may block for some milliseconds. Throws when the text cannot be embedded.
    func embed(_ text: String) throws -> [Float]
}

/// A failure of an embedder.
public struct EmbeddingError: Error, Equatable, Sendable, CustomStringConvertible {
    public var description: String

    public init(_ description: String) {
        self.description = description
    }
}

/// Float32 vectors as stored in the index (`dimension * 4` bytes in the byte order of the machine, which is
/// little endian on every platform Note62 runs on) and their comparison. The index is a cache and never moves
/// between machines, so the byte order does not matter.
enum VectorMath {
    static func encode(_ vector: [Float]) -> Data {
        vector.withUnsafeBytes { Data($0) }
    }

    static func decode(_ data: Data) -> [Float] {
        var result = [Float](repeating: 0, count: data.count / 4)
        result.withUnsafeMutableBytes { _ = data.copyBytes(to: $0) }
        return result
    }

    /// Scales the vector to unit length; a zero vector stays as it is.
    static func normalized(_ vector: [Float]) -> [Float] {
        var sum: Float = 0
        for value in vector { sum += value * value }
        guard sum > 0 else { return vector }
        let scale = 1 / sum.squareRoot()
        return vector.map { $0 * scale }
    }
}

/// Compares stored vectors with one query vector. The bytes of a stored vector may lie anywhere in a database
/// page, so each is copied into an aligned buffer first.
struct VectorScorer {
    let query: [Float]
    private var scratch: [Float]

    init(query: [Float]) {
        self.query = query
        scratch = [Float](repeating: 0, count: query.count)
    }

    /// The dot product (the cosine of unit vectors); 0 for a vector of another length.
    mutating func score(_ bytes: UnsafeRawBufferPointer) -> Float {
        let count = query.count
        guard count > 0, bytes.count == count * 4, let base = bytes.baseAddress else { return 0 }
        scratch.withUnsafeMutableBytes { $0.copyMemory(from: UnsafeRawBufferPointer(start: base, count: count * 4)) }
        #if canImport(Accelerate)
            var result: Float = 0
            vDSP_dotpr(query, 1, scratch, 1, &result, vDSP_Length(count))
            return result
        #else
            var result: Float = 0
            for index in 0..<count { result += query[index] * scratch[index] }
            return result
        #endif
    }
}

/// What has been embedded so far.
public struct EmbeddingStatus: Sendable, Hashable {
    /// The model of the stored vectors, nil while there are none.
    public var modelID: String?
    /// Parts (chunks) of notes in the index.
    public var chunks: Int
    /// Chunks that have a vector of the model above.
    public var embedded: Int

    public var isComplete: Bool { embedded >= chunks }
}
