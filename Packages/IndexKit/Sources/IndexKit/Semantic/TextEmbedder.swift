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
    /// How many calls of ``embed(_:)`` may run at the same time and gain speed from it (the ``IndexEnricher`` runs
    /// that many). One for a model that serializes its calls.
    var concurrency: Int { get }
    /// The vectors of several texts, in their order; nil for a text that cannot be embedded. An embedder may do
    /// them together (``SystemTextEmbedder`` puts several in one call of the model, docs/17). Throws only
    /// `CancellationError`.
    func embed(batch texts: [String]) throws -> [[Float]?]
    /// How many texts the ``IndexEnricher`` gives one call of ``embed(batch:)``.
    var batchSize: Int { get }
}

extension TextEmbedder {
    public var concurrency: Int { 1 }
    public var batchSize: Int { 1 }

    public func embed(batch texts: [String]) throws -> [[Float]?] {
        try texts.map { text in
            do {
                return try embed(text)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                return nil
            }
        }
    }
}

/// A failure of an embedder.
public struct EmbeddingError: Error, Equatable, Sendable, CustomStringConvertible {
    public var description: String

    public init(_ description: String) {
        self.description = description
    }
}

/// Vectors as stored in the index and their comparison.
///
/// A vector is stored as one Float32 (the scale, little endian) followed by one signed byte per component
/// (`round(value / scale)`, the scale is the largest component divided by 127). That is a quarter of the size of
/// Float32 and changes a cosine by less than 0.01, which does not change a ranking. The size matters in SQLite:
/// a row of 2 KB (512 Float32) is more than half of a 4 KB page, so every vector would take a page of its own
/// (measured: 32 000 chunks took 125 MiB instead of 62 MiB); a row of 516 bytes fits seven to a page.
enum VectorMath {
    static func encode(_ vector: [Float]) -> Data {
        let largest = vector.reduce(0) { max($0, abs($1)) }
        let scale = largest / 127
        var data = Data()
        data.reserveCapacity(4 + vector.count)
        withUnsafeBytes(of: scale.bitPattern.littleEndian) { data.append(contentsOf: $0) }
        for value in vector {
            let quantized = scale > 0 ? Int8(max(-127, min(127, (value / scale).rounded()))) : 0
            data.append(UInt8(bitPattern: quantized))
        }
        return data
    }

    static func decode(_ data: Data) -> [Float] {
        data.withUnsafeBytes { raw in
            guard raw.count >= 4 else { return [] }
            let scale = Float(bitPattern: UInt32(littleEndian: raw.loadUnaligned(as: UInt32.self)))
            return (4..<raw.count).map { Float(Int8(bitPattern: raw[$0])) * scale }
        }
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

/// Compares stored vectors with one query vector.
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
        guard count > 0, bytes.count == 4 + count else { return 0 }
        let scale = Float(bitPattern: UInt32(littleEndian: bytes.loadUnaligned(as: UInt32.self)))
        let components = bytes.baseAddress!.advanced(by: 4).assumingMemoryBound(to: Int8.self)
        var result: Float = 0
        #if canImport(Accelerate)
        vDSP_vflt8(components, 1, &scratch, 1, vDSP_Length(count))
        vDSP_dotpr(query, 1, scratch, 1, &result, vDSP_Length(count))
        #else
        for index in 0..<count { result += query[index] * Float(components[index]) }
        #endif
        return result * scale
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
