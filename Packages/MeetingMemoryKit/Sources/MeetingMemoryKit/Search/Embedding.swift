import Foundation
import NaturalLanguage

/// Turns text into a vector for semantic search. Always on-device.
public protocol TextEmbedder: Sendable {
    /// Changes whenever vectors from this embedder stop being comparable with older ones.
    var identifier: String { get }
    func embed(_ text: String) -> [Float]
}

public enum VectorMath {
    public static func normalized(_ vector: [Float]) -> [Float] {
        let norm = sqrt(vector.reduce(0) { $0 + $1 * $1 })
        guard norm > 0 else { return vector }
        return vector.map { $0 / norm }
    }

    /// Cosine similarity of two vectors (0 when either is empty or sizes differ).
    public static func cosine(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        var dot: Float = 0
        var normA: Float = 0
        var normB: Float = 0
        for index in a.indices {
            dot += a[index] * b[index]
            normA += a[index] * a[index]
            normB += b[index] * b[index]
        }
        guard normA > 0, normB > 0 else { return 0 }
        return dot / (normA.squareRoot() * normB.squareRoot())
    }

    public static func mean(_ vectors: [[Float]]) -> [Float] {
        guard let first = vectors.first else { return [] }
        var sum = Array(repeating: Float(0), count: first.count)
        var used = 0
        for vector in vectors where vector.count == first.count {
            for index in vector.indices { sum[index] += vector[index] }
            used += 1
        }
        guard used > 0 else { return [] }
        return sum.map { $0 / Float(used) }
    }
}

/// Deterministic feature-hashing embedder (stemmed unigrams + bigrams). Works everywhere,
/// needs no model, and is what the tests use.
public struct HashingEmbedder: TextEmbedder {
    public let dimension: Int
    public var identifier: String { "hash-\(dimension)-v1" }

    public init(dimension: Int = 512) {
        self.dimension = dimension
    }

    public func embed(_ text: String) -> [Float] {
        var vector = Array(repeating: Float(0), count: dimension)
        let terms = TextTools.terms(text)
        func add(_ feature: String, weight: Float) {
            let hash = Self.fnv1a(feature)
            let index = Int(hash % UInt64(dimension))
            let sign: Float = (hash >> 63) == 0 ? 1 : -1
            vector[index] += sign * weight
        }
        for term in terms { add(term, weight: 1) }
        if terms.count > 1 {
            for index in 0..<(terms.count - 1) { add(terms[index] + "_" + terms[index + 1], weight: 0.5) }
        }
        return VectorMath.normalized(vector)
    }

    static func fnv1a(_ text: String) -> UInt64 {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return hash
    }
}

/// Apple's built-in sentence embedding (NaturalLanguage). On-device; available on macOS and iOS.
public final class NLSentenceEmbedder: TextEmbedder, @unchecked Sendable {
    private let embedding: NLEmbedding
    private let lock = NSLock()
    public let identifier: String

    public init?(language: NLLanguage = .english) {
        guard let embedding = NLEmbedding.sentenceEmbedding(for: language) else { return nil }
        self.embedding = embedding
        self.identifier = "nl-sentence-\(language.rawValue)-r\(embedding.revision)-d\(embedding.dimension)"
    }

    public func embed(_ text: String) -> [Float] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return Array(repeating: 0, count: embedding.dimension) }
        lock.lock()
        let vector = embedding.vector(for: String(trimmed.prefix(2_000)))
        lock.unlock()
        guard let vector else { return Array(repeating: 0, count: embedding.dimension) }
        return VectorMath.normalized(vector.map(Float.init))
    }
}

/// Blends Apple's sentence embedding (meaning) with hashed terms (exact vocabulary), so
/// "budget" finds "two thousand dollars for ads" and exact names still matter.
public struct BlendedEmbedder: TextEmbedder {
    public let semantic: any TextEmbedder
    public let lexical: HashingEmbedder
    public let lexicalWeight: Float

    public init(semantic: any TextEmbedder, lexical: HashingEmbedder = HashingEmbedder(dimension: 256), lexicalWeight: Float = 0.5) {
        self.semantic = semantic
        self.lexical = lexical
        self.lexicalWeight = lexicalWeight
    }

    public var identifier: String { "blend(\(semantic.identifier),\(lexical.identifier),\(lexicalWeight))" }

    public func embed(_ text: String) -> [Float] {
        let a = semantic.embed(text)
        let b = lexical.embed(text).map { $0 * lexicalWeight }
        return VectorMath.normalized(a + b)
    }
}

public enum EmbedderFactory {
    /// The best embedder available on this device.
    public static func makeDefault() -> any TextEmbedder {
        if let sentence = NLSentenceEmbedder() {
            return BlendedEmbedder(semantic: sentence)
        }
        return HashingEmbedder()
    }
}
