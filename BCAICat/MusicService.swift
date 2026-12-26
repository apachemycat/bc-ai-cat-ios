import Foundation
import AVFoundation

/// One playlist entry from gz-ai-bc-server `GET /api/v1/music`.
struct MusicTrack: Decodable {
    let id: String
    let title: String
    let filename: String
    let size: Int
    let contentType: String
    let enabled: Bool
    let createdAt: TimeInterval

    enum CodingKeys: String, CodingKey {
        case id, title, filename, size, enabled
        case contentType = "content_type"
        case createdAt = "created_at"
    }
}

/// Background music playback, independent of listening/TTS.
///
/// Plays through the same AVAudioSession as `SpeechService` (iOS 18.2+
/// `.spokenAudio` injection), so music reaches the mic exactly like TTS.
/// Playlist comes from the server, files are cached in
/// `Documents/music_cache/` under the server filename, and playback uses a
/// shuffle bag: play every enabled track once in random order, then reshuffle.
@MainActor
final class MusicService: NSObject, AVAudioPlayerDelegate {
    var onStateChanged: (() -> Void)?

    private let speech: SpeechService
    private var player: AVAudioPlayer?
    private var tracks: [MusicTrack] = []
    private var order: [Int] = []
    private var position = 0
    private var failedIds: Set<String> = []
    private var generation = 0
    private var playing = false
    private var volume: Float = 0.5
    private var currentTrack: MusicTrack?
    private var interruptionObserver: NSObjectProtocol?
    private var mediaServicesObserver: NSObjectProtocol?

    var isPlaying: Bool { playing }
    var currentTitle: String { currentTrack?.title ?? "" }
    var cachedCount: Int {
        (try? FileManager.default.contentsOfDirectory(atPath: cacheDir.path))?.count ?? 0
    }

    private var cacheDir: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("music_cache", isDirectory: true)
    }

    init(speech: SpeechService) {
        self.speech = speech
        super.init()
        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let info = note.userInfo,
                  let raw = info[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: raw),
                  type == .ended else { return }
            Task { @MainActor [weak self] in
                guard let self, self.playing else { return }
                self.speech.activateSession()
                self.player?.play()
            }
        }
        mediaServicesObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.playing else { return }
                self.speech.activateSession()
                self.player?.play()
            }
        }
    }

    // MARK: - Public control

    func start(config: AppConfig) {
        volume = min(1, max(0, config.musicVolume))
        guard config.cloudSyncEnabled,
              !config.cloudServerURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            stop()
            return
        }
        playing = true
        generation += 1
        failedIds.removeAll()
        fetchPlaylist(config: config)
    }

    /// Re-fetch the playlist after a cloud sync; keeps the current track
    /// playing when it is still enabled.
    func refresh(config: AppConfig) {
        guard playing else { return }
        fetchPlaylist(config: config)
    }

    func stop() {
        playing = false
        generation += 1
        player?.stop()
        player = nil
        currentTrack = nil
        onStateChanged?()
    }

    func setVolume(_ value: Float) {
        volume = min(1, max(0, value))
        player?.volume = volume
    }

    // MARK: - Playlist

    private func fetchPlaylist(config: AppConfig) {
        let base = config.cloudServerURL.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: base + "/api/v1/music") else { return }
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        let token = config.cloudSyncToken.trimmingCharacters(in: .whitespacesAndNewlines)
        if !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        URLSession.shared.dataTask(with: request) { [weak self] data, _, _ in
            guard let data, let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let rawTracks = obj["tracks"] as? [[String: Any]] else { return }
            let decoded = rawTracks.compactMap { dict -> MusicTrack? in
                guard let data = try? JSONSerialization.data(withJSONObject: dict),
                      let track = try? JSONDecoder().decode(MusicTrack.self, from: data) else {
                    return nil
                }
                return track
            }
            Task { @MainActor [weak self] in
                self?.applyPlaylist(decoded.filter(\.enabled))
            }
        }.resume()
    }

    private func applyPlaylist(_ enabled: [MusicTrack]) {
        guard playing else { return }
        let currentId = currentTrack?.id
        pruneCache(keeping: Set(enabled.map(\.id)))
        tracks = enabled
        if enabled.isEmpty {
            player?.stop()
            player = nil
            currentTrack = nil
            onStateChanged?()
            return
        }
        if player == nil || (currentId != nil && !enabled.contains(where: { $0.id == currentId })) {
            // Nothing playing, or the current track left the playlist.
            failedIds.removeAll()
            reshuffle()
            playNext()
        } else if player != nil {
            // Keep current track; rebuild the bag around it.
            reshuffle(keepingFirst: currentId)
        }
        onStateChanged?()
    }

    private func pruneCache(keeping ids: Set<String>) {
        for name in (try? FileManager.default.contentsOfDirectory(atPath: cacheDir.path)) ?? [] {
            let prefix = (name as NSString).deletingPathExtension
            if !ids.contains(prefix) {
                try? FileManager.default.removeItem(at: cacheDir.appendingPathComponent(name))
            }
        }
    }

    private func reshuffle(keepingFirst id: String? = nil) {
        var indices = Array(tracks.indices)
        indices.shuffle()
        if let id, let first = indices.first(where: { tracks[$0].id == id }) {
            indices.remove(at: indices.firstIndex(of: first)!)
            indices.insert(first, at: 0)
        }
        order = indices
        position = 0
        failedIds.removeAll()
    }

    // MARK: - Playback

    private func playNext() {
        guard playing, !tracks.isEmpty else { return }
        while position < order.count {
            let track = tracks[order[position]]
            position += 1
            if failedIds.contains(track.id) { continue }
            let gen = generation
            downloadIfNeeded(track, config: currentConfig) { [weak self] url in
                guard let self, self.playing, gen == self.generation else { return }
                guard let url else {
                    self.failedIds.insert(track.id)
                    self.playNext()
                    return
                }
                do {
                    let newPlayer = try AVAudioPlayer(contentsOf: url)
                    newPlayer.delegate = self
                    newPlayer.volume = self.volume
                    newPlayer.prepareToPlay()
                    newPlayer.play()
                    self.player = newPlayer
                    self.currentTrack = track
                    self.onStateChanged?()
                } catch {
                    self.failedIds.insert(track.id)
                    self.playNext()
                }
            }
            return
        }
        // Bag exhausted (or all remaining failed): reshuffle and continue.
        // If every track failed this round, wait for the next refresh.
        if failedIds.count >= tracks.count {
            failedIds.removeAll()
            return
        }
        reshuffle()
        playNext()
    }

    private var currentConfig: AppConfig { AppConfigStore.load() }

    private func fileURL(for track: MusicTrack) -> URL {
        cacheDir.appendingPathComponent(URL(fileURLWithPath: track.filename).lastPathComponent)
    }

    private func downloadIfNeeded(_ track: MusicTrack, config: AppConfig,
                                  completion: @escaping (URL?) -> Void) {
        let dest = fileURL(for: track)
        if let size = try? dest.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 0 {
            completion(dest)
            return
        }
        let base = config.cloudServerURL.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: base + "/api/v1/music/\(track.id)/file") else {
            completion(nil)
            return
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 60
        let token = config.cloudSyncToken.trimmingCharacters(in: .whitespacesAndNewlines)
        if !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        URLSession.shared.dataTask(with: request) { data, response, _ in
            let ok = data != nil && (response as? HTTPURLResponse)?.statusCode == 200
            var written: URL? = nil
            if ok, let data {
                do {
                    let dir = dest.deletingLastPathComponent()
                    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                    let tmp = dir.appendingPathComponent(dest.lastPathComponent + ".tmp")
                    try data.write(to: tmp, options: .atomic)
                    try? FileManager.default.removeItem(at: dest)
                    try FileManager.default.moveItem(at: tmp, to: dest)
                    written = dest
                } catch {
                    written = nil
                }
            }
            DispatchQueue.main.async { completion(written) }
        }.resume()
    }

    // MARK: - AVAudioPlayerDelegate

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor [weak self] in
            guard let self, self.playing else { return }
            self.playNext()
        }
    }
}
