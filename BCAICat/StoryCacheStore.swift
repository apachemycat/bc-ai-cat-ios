import Foundation

/// Persistent story library (Documents/story_cache.json) — L1 of the
/// story-mode cache. Generated stories are stored whole (title +
/// segments + the theme/style they were made for); a story played
/// within `dedupHours` is not picked again. Entries expire after
/// `ttlDays` and the store is capped at `maxEntries` (oldest first).
/// Played-story timestamps are kept separately to enforce
/// `storyMaxPerHour` and to rotate `storyThemes`.
final class StoryCacheStore {
    struct Entry: Codable, Identifiable {
        var id: UUID
        var title: String
        var segments: [String]
        var theme: String
        var style: String
        var createdAt: TimeInterval
        var lastPlayedAt: TimeInterval
        var playCount: Int

        init(title: String, segments: [String], theme: String, style: String) {
            self.id = UUID()
            self.title = title
            self.segments = segments
            self.theme = theme
            self.style = style
            self.createdAt = Date().timeIntervalSince1970
            self.lastPlayedAt = 0
            self.playCount = 0
        }
    }

    private let lock = NSLock()
    private var entries: [Entry] = []
    private var playedTimestamps: [TimeInterval] = []
    private let fileURL: URL

    init() {
        fileURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("story_cache.json")
        load()
    }

    /// Oldest unplayed entry for the theme (any style), skipping entries
    /// played within `dedupHours`. Returns nil when the library has
    /// nothing fresh to play.
    func nextUnplayed(theme: String, dedupHours: Int, ttlDays: Int) -> Entry? {
        lock.lock()
        defer { lock.unlock() }
        pruneLocked(ttlDays: ttlDays)
        let now = Date().timeIntervalSince1970
        let dedupCutoff = now - TimeInterval(max(1, dedupHours)) * 3600
        return entries
            .filter { $0.theme == theme && ($0.lastPlayedAt == 0 || $0.lastPlayedAt < dedupCutoff) }
            .sorted { $0.createdAt < $1.createdAt }
            .first
    }

    func add(title: String, segments: [String], theme: String, style: String,
             maxEntries: Int, ttlDays: Int) -> Entry {
        lock.lock()
        defer { lock.unlock() }
        pruneLocked(ttlDays: ttlDays)
        let entry = Entry(title: title, segments: segments, theme: theme, style: style)
        entries.append(entry)
        let cap = max(1, maxEntries)
        if entries.count > cap {
            entries.sort { $0.createdAt < $1.createdAt }
            entries = Array(entries.suffix(cap))
        }
        saveLocked()
        return entry
    }

    func recordPlayed(id: UUID) {
        lock.lock()
        defer { lock.unlock() }
        let now = Date().timeIntervalSince1970
        if let idx = entries.firstIndex(where: { $0.id == id }) {
            entries[idx].lastPlayedAt = now
            entries[idx].playCount += 1
        }
        playedTimestamps.append(now)
        let cutoff = now - 3600
        playedTimestamps.removeAll { $0 < cutoff }
        saveLocked()
    }

    func playedCountLastHour() -> Int {
        lock.lock()
        defer { lock.unlock() }
        let cutoff = Date().timeIntervalSince1970 - 3600
        playedTimestamps.removeAll { $0 < cutoff }
        return playedTimestamps.count
    }

    func totalPlayed() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return entries.reduce(0) { $0 + $1.playCount }
    }

    func count() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return entries.count
    }

    /// Drop unplayed entries of a theme (used when the theme changes,
    /// so stale stories are not picked at the next story boundary).
    /// Played entries are kept for dedup bookkeeping until TTL expiry.
    func dropUnplayed(theme: String) {
        lock.lock()
        defer { lock.unlock() }
        entries.removeAll { $0.theme == theme && $0.lastPlayedAt == 0 }
        saveLocked()
    }

    // MARK: - Persistence

    private struct Persisted: Codable {
        var entries: [Entry]
        var playedTimestamps: [TimeInterval]
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode(Persisted.self, from: data) else { return }
        entries = decoded.entries
        playedTimestamps = decoded.playedTimestamps
        pruneLocked(ttlDays: 30)
    }

    private func saveLocked() {
        guard let data = try? JSONEncoder().encode(Persisted(entries: entries,
                                                             playedTimestamps: playedTimestamps)) else { return }
        let tmp = fileURL.appendingPathExtension("tmp")
        do {
            try data.write(to: tmp, options: .atomic)
            try? FileManager.default.removeItem(at: fileURL)
            try FileManager.default.moveItem(at: tmp, to: fileURL)
        } catch {
            try? FileManager.default.removeItem(at: tmp)
        }
    }

    private func pruneLocked(ttlDays: Int) {
        let cutoff = Date().timeIntervalSince1970 - TimeInterval(max(1, ttlDays)) * 24 * 3600
        entries.removeAll { $0.createdAt < cutoff }
    }
}
