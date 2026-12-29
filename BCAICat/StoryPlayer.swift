import Foundation

/// Story-mode playback state machine, independent of QAService:
/// `idle → generating → playing → gap → playing → … → cooldown → generating`.
///
/// All timing runs on the main queue (App foreground only — iOS
/// suspends the app when locked, which pauses the timer; that is
/// expected and documented in the UI). Generation runs on a utility
/// queue. A segment is only spoken when TTS is idle and, with
/// `storyIdleOnly`, no question arrived within
/// `storyIdleThresholdSec`; QA / gift speech therefore always wins
/// and a story segment is never interrupted mid-sentence.
///
/// Generation triggers only when the L1 cache has no fresh story
/// for the effective theme. While a story plays, the next one is
/// pre-generated into the cache (L2) when `storyPrefetchNext` is on.
@MainActor
final class StoryPlayer {
    enum Phase: Equatable {
        case idle, generating, playing, gap, cooldown, backoff
    }

    struct Snapshot: Equatable {
        var enabled: Bool = false
        var theme: String = ""
        var currentTitle: String = ""
        var segmentIndex: Int = 0
        var segmentTotal: Int = 0
        var phase: Phase = .idle
        var lastError: String = ""
        var cacheCount: Int = 0
        var playedCount: Int = 0
    }

    /// Called on the main actor before a segment is spoken; AppModel
    /// applies the compliance gate and TTS.
    var onSegment: ((String, String) -> Void)?
    var onStateChanged: (() -> Void)?

    /// Whole-story compliance: returns sanitized segments, or nil when
    /// the story must be held (confirmMode pending) and dropped.
    var sanitizeStory: (([String]) -> [String]?)?

    var configProvider: () -> AppConfig = { AppConfig() }
    var isSpeaking: () -> Bool = { false }
    var lastQuestionAt: () -> TimeInterval = { 0 }
    /// Whether the host app is in listening mode (keep-alive running).
    var isListening: () -> Bool = { false }

    private let cache = StoryCacheStore()
    private let queue = DispatchQueue(label: "com.bcaicat.story", qos: .utility)
    private var timer: DispatchSourceTimer?
    private var phase: Phase = .idle
    private var current: StoryCacheStore.Entry?
    private var segmentIndex = 0
    private var generation = 0
    private var prefetchInFlight = false
    private var lastTheme = ""
    private(set) var snapshot = Snapshot()

    func start() {
        let config = configProvider()
        guard config.storyModeEnabled else { return }
        guard effectiveTheme(config).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false else {
            snapshot.lastError = "未设置故事主题"
            publish()
            return
        }
        guard phase == .idle else { return }
        snapshot.lastError = ""
        acquireStory()
    }

    func stop() {
        generation += 1
        timer?.cancel()
        timer = nil
        phase = .idle
        current = nil
        segmentIndex = 0
        prefetchInFlight = false
        publish()
    }

    /// Skip the current story: during play/gap the next timer fire
    /// jumps to the story boundary; when idle it starts a fresh story.
    func nextStory() {
        guard configProvider().storyModeEnabled else { return }
        switch phase {
        case .playing, .gap:
            generation += 1
            timer?.cancel()
            timer = nil
            current = nil
            segmentIndex = 0
            schedule(after: Double(max(0, configProvider().storyCooldownSec))) {
                [weak self] in self?.acquireStory()
            }
        case .idle, .backoff:
            generation += 1
            timer?.cancel()
            timer = nil
            acquireStory()
        case .cooldown:
            break
        case .generating:
            generation += 1
            timer?.cancel()
            timer = nil
            acquireStory()
        }
    }

    /// Call after any config change (local save or remote patch):
    /// theme changes drop unplayed cache entries for the old theme
    /// and invalidate in-flight generations; disabling stops play.
    func noteConfigChanged() {
        let config = configProvider()
        let theme = effectiveTheme(config)
        if !lastTheme.isEmpty && theme != lastTheme {
            cache.dropUnplayed(theme: lastTheme)
            generation += 1
            prefetchInFlight = false
        }
        lastTheme = theme
        if !config.storyModeEnabled {
            if phase != .idle { stop() }
            publish()
            return
        }
        if phase == .idle && isListening() {
            start()
        }
        publish()
    }

    // MARK: - Acquisition

    private func acquireStory() {
        let config = configProvider()
        guard config.storyModeEnabled, isListening() else {
            if phase != .idle { stop() }
            return
        }
        let theme = effectiveTheme(config)
        guard !theme.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            snapshot.lastError = "未设置故事主题"
            phase = .idle
            publish()
            return
        }
        if config.storyMaxPerHour > 0 && cache.playedCountLastHour() >= config.storyMaxPerHour {
            phase = .backoff
            snapshot.lastError = "已达每小时故事上限（\(config.storyMaxPerHour) 篇）"
            publish()
            schedule(after: 600) { [weak self] in self?.acquireStory() }
            return
        }
        if let entry = cache.nextUnplayed(theme: theme,
                                          dedupHours: config.storyDedupHours,
                                          ttlDays: config.storyCacheTtlDays) {
            startPlaying(entry)
            return
        }
        generateAndPlay(theme: theme, generation: generation)
    }

    private func generateAndPlay(theme: String, generation gen: Int) {
        phase = .generating
        publish()
        let config = configProvider()
        queue.async { [weak self] in
            let result = StoryGenerator.generate(theme: theme, config: config)
            DispatchQueue.main.async { [weak self] in
                guard let self = self, gen == self.generation, self.phase == .generating else { return }
                switch result {
                case .success(let story):
                    var segments = story.segments
                    if let sanitize = self.sanitizeStory {
                        guard let cleaned = sanitize(segments) else {
                            self.fail("故事命中合规待确认，已跳过")
                            return
                        }
                        segments = cleaned
                    }
                    let entry = self.cache.add(title: story.title, segments: segments,
                                               theme: theme, style: config.storyStyle,
                                               maxEntries: config.storyCacheMax,
                                               ttlDays: config.storyCacheTtlDays)
                    self.startPlaying(entry)
                case .failure(let failure):
                    self.fail(failure.message)
                }
            }
        }
    }

    private func fail(_ message: String) {
        phase = .backoff
        snapshot.lastError = message
        publish()
        schedule(after: 60) { [weak self] in self?.acquireStory() }
    }

    // MARK: - Playback

    private func startPlaying(_ entry: StoryCacheStore.Entry) {
        current = entry
        segmentIndex = 0
        phase = .playing
        snapshot.lastError = ""
        publish()
        speakCurrentSegment()
    }

    private func speakCurrentSegment() {
        guard let entry = current, segmentIndex < entry.segments.count else {
            current = nil
            phase = .cooldown
            schedule(after: Double(max(0, configProvider().storyCooldownSec))) {
                [weak self] in self?.acquireStory()
            }
            publish()
            return
        }
        let config = configProvider()
        guard !isSpeaking() && idleOk(config) else {
            // QA / gift speech wins; poll again shortly.
            phase = .gap
            schedule(after: 3) { [weak self] in self?.speakCurrentSegment() }
            publish()
            return
        }
        onSegment?(entry.segments[segmentIndex], entry.title)
        if segmentIndex == 0 {
            cache.recordPlayed(id: entry.id)
            maybePrefetch()
        }
        if segmentIndex + 1 < entry.segments.count {
            segmentIndex += 1
            phase = .gap
            schedule(after: Double(max(10, config.storyGapSec))) {
                [weak self] in self?.speakCurrentSegment()
            }
        } else {
            current = nil
            segmentIndex = 0
            phase = .cooldown
            schedule(after: Double(max(0, config.storyCooldownSec))) {
                [weak self] in self?.acquireStory()
            }
        }
        publish()
    }

    private func idleOk(_ config: AppConfig) -> Bool {
        guard config.storyIdleOnly else { return true }
        return Date().timeIntervalSince1970 - lastQuestionAt()
            >= TimeInterval(max(5, config.storyIdleThresholdSec))
    }

    private func maybePrefetch() {
        let config = configProvider()
        guard config.storyPrefetchNext, !prefetchInFlight,
              !ProcessInfo.processInfo.isLowPowerModeEnabled else { return }
        let nextTheme = effectiveTheme(config)
        guard !nextTheme.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        if cache.nextUnplayed(theme: nextTheme, dedupHours: config.storyDedupHours,
                              ttlDays: config.storyCacheTtlDays) != nil {
            return
        }
        prefetchInFlight = true
        let gen = generation
        queue.async { [weak self] in
            let result = StoryGenerator.generate(theme: nextTheme, config: config)
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.prefetchInFlight = false
                guard gen == self.generation else { return }
                if case .success(let story) = result {
                    var segments = story.segments
                    if let sanitize = self.sanitizeStory, let cleaned = sanitize(segments) {
                        segments = cleaned
                    } else if self.sanitizeStory != nil {
                        return // held for confirmation: do not cache
                    }
                    _ = self.cache.add(title: story.title, segments: segments,
                                       theme: nextTheme, style: config.storyStyle,
                                       maxEntries: config.storyCacheMax,
                                       ttlDays: config.storyCacheTtlDays)
                    self.publish()
                }
            }
        }
    }

    // MARK: - Helpers

    private func effectiveTheme(_ config: AppConfig) -> String {
        let themes = config.storyThemes
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if !themes.isEmpty {
            return themes[cache.totalPlayed() % themes.count]
        }
        return config.storyTheme.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func schedule(after delay: TimeInterval, _ action: @escaping @MainActor () -> Void) {
        timer?.cancel()
        let source = DispatchSource.makeTimerSource(queue: .main)
        source.schedule(deadline: .now() + max(0, delay))
        source.setEventHandler {
            Task { @MainActor in
                action()
            }
        }
        timer = source
        source.resume()
    }

    private func publish() {
        let config = configProvider()
        snapshot.enabled = config.storyModeEnabled
        snapshot.theme = effectiveTheme(config)
        snapshot.currentTitle = current?.title ?? ""
        snapshot.segmentIndex = segmentIndex
        snapshot.segmentTotal = current?.segments.count ?? 0
        snapshot.phase = phase
        snapshot.cacheCount = cache.count()
        snapshot.playedCount = cache.totalPlayed()
        onStateChanged?()
    }
}
