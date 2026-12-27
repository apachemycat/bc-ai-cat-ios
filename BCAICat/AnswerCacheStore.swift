import Foundation

/// Persistent answer cache (Documents/answer_cache.json).
///
/// LLM answers are recorded here; a later question with similarity >=
/// threshold that was seen at least `minOccurrences` times is answered
/// from disk instead of calling the LLM. Entries expire after `ttl`
/// and the store is capped at `maxEntries`. Similarity mirrors
/// `QuestionPipeline.similarity` (bigram Dice on normalized keys).
final class AnswerCacheStore {
    static let maxEntries = 200
    static let ttl: TimeInterval = 7 * 24 * 3600
    static let minOccurrences = 2
    static let mergeSimilarity = 0.90

    struct Entry: Codable {
        var question: String
        var answer: String
        var count: Int
        var updatedAt: TimeInterval
    }

    private let lock = NSLock()
    private var entries: [Entry] = []
    private let fileURL: URL

    init() {
        fileURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("answer_cache.json")
        load()
    }

    func lookup(_ question: String, similarity threshold: Double) -> String? {
        lock.lock()
        defer { lock.unlock() }
        pruneLocked()
        let qk = Self.key(question)
        guard !qk.isEmpty else { return nil }
        var best: (similarity: Double, answer: String)? = nil
        for entry in entries where entry.count >= Self.minOccurrences {
            let sim = Self.similarityKeys(qk, Self.key(entry.question))
            if sim >= threshold && (best == nil || sim > best!.similarity) {
                best = (sim, entry.answer)
            }
        }
        return best?.answer
    }

    func record(question: String, answer: String) {
        lock.lock()
        defer { lock.unlock() }
        pruneLocked()
        let qk = Self.key(question)
        guard !qk.isEmpty, !answer.isEmpty else { return }
        let now = Date().timeIntervalSince1970
        if let idx = entries.indices.first(where: {
            Self.similarityKeys(qk, Self.key(entries[$0].question)) >= Self.mergeSimilarity
        }) {
            entries[idx].count += 1
            entries[idx].answer = answer
            entries[idx].updatedAt = now
        } else {
            entries.append(Entry(question: question, answer: answer, count: 1, updatedAt: now))
        }
        if entries.count > Self.maxEntries {
            entries.sort { $0.updatedAt > $1.updatedAt }
            entries.removeSubrange(entries.count - Self.maxEntries...)
        }
        saveLocked()
    }

    func clear() {
        lock.lock()
        entries.removeAll()
        saveLocked()
        lock.unlock()
    }

    // MARK: - Persistence

    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([Entry].self, from: data) else { return }
        entries = decoded
        pruneLocked()
    }

    private func saveLocked() {
        guard let data = try? JSONEncoder().encode(entries) else { return }
        let tmp = fileURL.appendingPathExtension("tmp")
        do {
            try data.write(to: tmp, options: .atomic)
            try? FileManager.default.removeItem(at: fileURL)
            try FileManager.default.moveItem(at: tmp, to: fileURL)
        } catch {
            try? FileManager.default.removeItem(at: tmp)
        }
    }

    private func pruneLocked() {
        let cutoff = Date().timeIntervalSince1970 - Self.ttl
        entries.removeAll { $0.updatedAt < cutoff }
    }

    // MARK: - Text similarity (same normalization as QuestionPipeline)

    static func key(_ text: String) -> String {
        let scalars = text.unicodeScalars.filter { scalar in
            !CharacterSet.whitespacesAndNewlines.contains(scalar)
                && !CharacterSet.punctuationCharacters.contains(scalar)
                && !CharacterSet.symbols.contains(scalar)
        }
        return String(String.UnicodeScalarView(scalars))
    }

    static func similarityKeys(_ a: String, _ b: String) -> Double {
        if a.isEmpty || b.isEmpty { return 0 }
        if a == b { return 1 }
        var ca: [String: Int] = [:]
        var cb: [String: Int] = [:]
        for g in grams(a) { ca[g, default: 0] += 1 }
        for g in grams(b) { cb[g, default: 0] += 1 }
        var inter = 0
        for (g, v) in ca { inter += min(v, cb[g] ?? 0) }
        let total = ca.values.reduce(0, +) + cb.values.reduce(0, +)
        return total > 0 ? 2.0 * Double(inter) / Double(total) : 0
    }

    private static func grams(_ s: String) -> [String] {
        let chars = Array(s)
        var out: [String] = []
        for (i, ch) in chars.enumerated() {
            out.append(String(ch))
            if i + 1 < chars.count { out.append(String(chars[i...i + 1])) }
        }
        return out
    }
}
