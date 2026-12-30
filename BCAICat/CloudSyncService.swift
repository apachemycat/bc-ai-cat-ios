import Foundation

/// Snapshot of the cloud sync status shown by the UI.
struct CloudSyncState: Equatable {
    var lastAt: TimeInterval = 0
    var lastOk: Bool = false
    var message: String = ""
    var serverTime: TimeInterval = 0
    var configVersion: Int = 0
    var configHash: String = ""
    var configChanged: Bool = false
    var commands: Int = 0
    var deviceId: String = ""
    var requestBytes: Int = 0
    var responseBytes: Int = 0
    var pendingAcks: Int = 0
    var nextAt: TimeInterval = 0
    var effectiveIntervalSec: Int = 0
    var running: Bool = false
    var lastElapsedMs: Int = 0
}

/// Runtime values pushed from the main app (UI thread) to the sync queue.
struct CloudRuntimeSnapshot {
    var listening: Bool = false
    var extensionRunning: Bool = false
    var lastOCR: String = ""
    var lastQuestion: String = ""
    var lastAnswer: String = ""
    var lastError: String = ""
    var isSpeaking: Bool = false
    var askCount: Int = 0
    var answerCount: Int = 0
    var llmCalls: Int = 0
    var cacheHits: Int = 0
    var ruleHits: Int = 0
    var ttsChars: Int = 0
    var compliancePending: Int = 0
    var lastAnswerAt: TimeInterval = 0
    var lastAnswerQuestion: String = ""
    var batteryPercent: Int = 100
    var charging: Bool = true
    var powerSave: Bool = false
    var musicEnabled: Bool = false
    var musicCurrentTrack: String = ""
    var musicCachedCount: Int = 0
    var storyEnabled: Bool = false
    var storyTheme: String = ""
    var storyCurrentTitle: String = ""
    var storySegmentIndex: Int = 0
    var storySegmentTotal: Int = 0
    var storyPhase: String = "idle"
    var storyCacheCount: Int = 0
    var storyPlayedCount: Int = 0
    var startedAt: TimeInterval = Date().timeIntervalSince1970
}

struct CloudSyncError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// Low-power cloud sync client for gz-ai-bc-server.
///
/// One request per interval (default 10 minutes, 60–3600s) does all jobs:
/// report a compact status snapshot, fetch config (server omits it when the
/// local config hash matches), pull queued commands and acknowledge the
/// previous batch. No long-lived connection, no extra wake lock; failures use
/// exponential backoff capped at the configured interval.
final class CloudSyncService {
    var onStateChanged: ((CloudSyncState) -> Void)?
    var onConfigUpdated: ((AppConfig) -> Void)?
    /// Fired on the main queue after every successful sync; AppModel uses it
    /// to refresh the background-music playlist.
    var onSyncCompleted: (() -> Void)?
    var onReload: (() -> Void)?
    var onClearSession: (() -> Void)?
    /// Story-mode commands: start_story / stop_story / next_story /
    /// set_story_theme (payload carries "theme" for the last one).
    var onStoryCommand: ((String, [String: Any]) -> Void)?

    private enum Prefs {
        static let lastAt = "bcaicat.cloud.lastAt"
        static let nextAt = "bcaicat.cloud.nextAt"
        static let lastOk = "bcaicat.cloud.lastOk"
        static let message = "bcaicat.cloud.message"
    }

    private let queue = DispatchQueue(label: "com.bcaicat.cloud-sync", qos: .utility)
    private let runtimeLock = NSLock()
    private var runtime = CloudRuntimeSnapshot()
    private let session: URLSession
    private var timer: DispatchSourceTimer?
    private var started = false
    private var failures = 0
    private var serverIntervalSec = 0
    private var pendingAcks: [[String: Any]] = []
    private var state = CloudSyncState()

    init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 25
        configuration.waitsForConnectivity = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: configuration)

        let defaults = UserDefaults.standard
        state.lastAt = defaults.double(forKey: Prefs.lastAt)
        state.lastOk = defaults.bool(forKey: Prefs.lastOk)
        state.message = defaults.string(forKey: Prefs.message) ?? ""
    }

    // MARK: - Public API

    func start() {
        queue.async { [weak self] in self?.startOnQueue() }
    }

    func stop() {
        queue.async { [weak self] in
            guard let self = self else { return }
            self.timer?.cancel()
            self.timer = nil
            self.started = false
        }
    }

    func updateRuntime(_ snapshot: CloudRuntimeSnapshot) {
        runtimeLock.lock()
        runtime = snapshot
        runtimeLock.unlock()
    }

    /// Wake the scheduler after local cloud settings (URL/token/enable/interval) change.
    func onSettingsChanged() {
        queue.async { [weak self] in
            guard let self = self else { return }
            self.serverIntervalSec = 0
            self.failures = 0
            let config = AppConfigStore.load()
            self.state.deviceId = config.deviceId
            self.state.effectiveIntervalSec = self.effectiveInterval(config)
            if config.cloudSyncEnabled && !self.trimmedBaseURL(config).isEmpty {
                self.state.message = "配置已更新，等待同步"
                self.scheduleTimer(delay: 1.0)
            } else {
                self.cancelTimer()
                self.state.nextAt = 0
                self.state.message = config.cloudSyncEnabled ? "等待同步" : "已关闭云同步"
                self.publish()
            }
        }
    }

    func requestSyncNow() {
        queue.async { [weak self] in
            guard let self = self else { return }
            let config = AppConfigStore.load()
            guard config.cloudSyncEnabled && !self.trimmedBaseURL(config).isEmpty else { return }
            self.scheduleTimer(delay: 0.0)
        }
    }

    // MARK: - Scheduler (queue only)

    private func startOnQueue() {
        guard !started else { return }
        started = true
        let defaults = UserDefaults.standard
        let savedNext = defaults.double(forKey: Prefs.nextAt)
        let config = AppConfigStore.load()
        state.deviceId = config.deviceId
        state.effectiveIntervalSec = effectiveInterval(config)
        let now = Date().timeIntervalSince1970
        guard config.cloudSyncEnabled, !trimmedBaseURL(config).isEmpty else {
            nextAt = 0
            state.nextAt = 0
            publish()
            return
        }
        let interval = Double(effectiveInterval(config))
        var next: TimeInterval
        if savedNext > now {
            next = savedNext
        } else if state.lastAt > 0 && state.lastAt + interval > now {
            next = state.lastAt + interval
        } else {
            next = now + 2.0
        }
        if next < now - 3600 {
            next = now + 2.0
        }
        scheduleTimer(delay: max(0, next - now))
    }

    private var nextAt: TimeInterval = 0

    private func scheduleTimer(delay: TimeInterval) {
        cancelTimer()
        let safeDelay = max(0.0, delay)
        let deadline = Date().timeIntervalSince1970 + safeDelay
        nextAt = deadline
        state.nextAt = deadline
        UserDefaults.standard.set(deadline, forKey: Prefs.nextAt)
        let source = DispatchSource.makeTimerSource(queue: queue)
        source.schedule(deadline: .now() + safeDelay, repeating: .never,
                        leeway: .milliseconds(500))
        source.setEventHandler { [weak self] in
            guard let self = self else { return }
            self.timer = nil
            self.timerFired()
        }
        timer = source
        source.resume()
        publish()
    }

    private func cancelTimer() {
        timer?.cancel()
        timer = nil
    }

    private func timerFired() {
        let config = AppConfigStore.load()
        guard config.cloudSyncEnabled, !trimmedBaseURL(config).isEmpty else {
            nextAt = 0
            state.nextAt = 0
            state.running = false
            publish()
            return
        }
        do {
            let followup = try performSync(config: config)
            failures = 0
            let latest = AppConfigStore.load()
            state.effectiveIntervalSec = effectiveInterval(latest)
            let delay = followup ? 3.0 : Double(effectiveInterval(latest))
            scheduleTimer(delay: delay)
        } catch {
            failures += 1
            let latest = AppConfigStore.load()
            let interval = Double(effectiveInterval(latest))
            let backoff = min(interval, 60.0 * pow(2.0, Double(min(failures - 1, 6))))
            let now = Date().timeIntervalSince1970
            state.lastAt = now
            state.lastOk = false
            state.message = String(error.localizedDescription.prefix(180))
            state.running = false
            state.effectiveIntervalSec = effectiveInterval(latest)
            savePrefs()
            scheduleTimer(delay: backoff)
        }
    }

    private func effectiveInterval(_ config: AppConfig) -> Int {
        if serverIntervalSec >= 60 && serverIntervalSec <= 3600 {
            return serverIntervalSec
        }
        return min(3600, max(60, config.cloudSyncIntervalSec))
    }

    private func publish() {
        let snapshot = state
        onStateChanged?(snapshot)
    }

    private func savePrefs() {
        let defaults = UserDefaults.standard
        defaults.set(state.lastAt, forKey: Prefs.lastAt)
        defaults.set(state.nextAt, forKey: Prefs.nextAt)
        defaults.set(state.lastOk, forKey: Prefs.lastOk)
        defaults.set(state.message, forKey: Prefs.message)
    }

    private func trimmedBaseURL(_ config: AppConfig) -> String {
        config.cloudServerURL.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    // MARK: - Sync round trip (queue only)

    private func performSync(config: AppConfig) throws -> Bool {
        let base = trimmedBaseURL(config)
        guard base.hasPrefix("http://") || base.hasPrefix("https://"),
              let url = URL(string: base + "/api/v1/sync") else {
            throw CloudSyncError("invalid cloud server url")
        }
        let deviceId = config.deviceId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !deviceId.isEmpty else {
            throw CloudSyncError("device_id missing")
        }
        let sentAcks = pendingAcks
        let payload: [String: Any] = [
            "device_id": deviceId,
            "device_name": config.deviceName.isEmpty ? deviceId : config.deviceName,
            "platform": "ios",
            "app_version": appVersion(),
            "config_hash": config.cloudConfigHash,
            "config_version": config.cloudConfigVersion,
            "sync_interval_sec": min(3600, max(60, config.cloudSyncIntervalSec)),
            "status": buildStatus(config: config),
            "command_results": sentAcks
        ]
        let body: Data
        do {
            body = try JSONSerialization.data(withJSONObject: payload, options: [])
        } catch {
            throw CloudSyncError("encode failed")
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("gz-ai-bc-cloud-sync/\(appVersion())",
                         forHTTPHeaderField: "User-Agent")
        let token = config.cloudSyncToken.trimmingCharacters(in: .whitespacesAndNewlines)
        if !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = body

        let started = Date().timeIntervalSince1970
        let (responseData, response, requestError) = httpPost(request)
        if let error = requestError {
            throw CloudSyncError(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else {
            throw CloudSyncError("bad response")
        }
        guard let data = responseData else {
            throw CloudSyncError("empty response")
        }
        if !(200...299).contains(http.statusCode) {
            let text = String(data: data, encoding: .utf8) ?? ""
            throw CloudSyncError("HTTP \(http.statusCode): \(text.prefix(160))")
        }
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw CloudSyncError("bad response")
        }
        guard boolValue(obj["ok"]) == true else {
            throw CloudSyncError(stringValue(obj["error"]) ?? "bad response")
        }

        // Drop acks that were included in this successful request.
        if !sentAcks.isEmpty {
            let sentIds = Set(sentAcks.compactMap { int64Value($0["id"]) })
            pendingAcks.removeAll { ack in
                guard let id = int64Value(ack["id"]) else { return false }
                return sentIds.contains(id)
            }
        }

        let changed = boolValue(obj["config_changed"]) == true
        if changed, let cfg = obj["config"] as? [String: Any] {
            let patch = cfg["settings"] as? [String: Any] ?? [:]
            var updated = AppConfigStore.load().applyingRemotePatch(patch)
            updated.cloudConfigHash = String((stringValue(obj["config_hash"]) ?? "").prefix(64))
            updated.cloudConfigVersion = max(0, intValue(obj["config_version"]) ?? 0)
            AppConfigStore.save(updated)
            DispatchQueue.main.async { [weak self] in
                self?.onConfigUpdated?(updated)
            }
            if boolValue(cfg["reload"]) ?? true {
                DispatchQueue.main.async { [weak self] in
                    self?.onReload?()
                }
            }
        }

        if let serverInterval = intValue(obj["sync_interval_sec"]),
           serverInterval >= 60, serverInterval <= 3600 {
            serverIntervalSec = serverInterval
        } else {
            serverIntervalSec = 0
        }

        var executed = 0
        var followup = false
        if let commands = obj["commands"] as? [[String: Any]] {
            for command in commands {
                let cid = int64Value(command["id"]) ?? 0
                let type = stringValue(command["type"]) ?? ""
                let payload = command["payload"] as? [String: Any] ?? [:]
                var ack: [String: Any] = ["id": NSNumber(value: cid)]
                switch type {
                case "reload_config":
                    var current = AppConfigStore.load()
                    current.cloudConfigHash = ""
                    current.cloudConfigVersion = 0
                    AppConfigStore.save(current)
                    DispatchQueue.main.async { [weak self] in
                        self?.onConfigUpdated?(current)
                    }
                    ack["ok"] = true
                    ack["result"] = "config hash cleared"
                    followup = true
                case "apply_settings":
                    let updated = AppConfigStore.load().applyingRemotePatch(payload)
                    AppConfigStore.save(updated)
                    DispatchQueue.main.async { [weak self] in
                        self?.onConfigUpdated?(updated)
                        self?.onReload?()
                    }
                    ack["ok"] = true
                    ack["result"] = "applied"
                case "reload":
                    DispatchQueue.main.async { [weak self] in
                        self?.onReload?()
                    }
                    ack["ok"] = true
                    ack["result"] = "reloaded"
                case "clear_session":
                    DispatchQueue.main.async { [weak self] in
                        self?.onClearSession?()
                    }
                    ack["ok"] = true
                    ack["result"] = "cleared"
                case "start_story", "stop_story", "next_story", "set_story_theme":
                    DispatchQueue.main.async { [weak self] in
                        self?.onStoryCommand?(type, payload)
                    }
                    ack["ok"] = true
                    ack["result"] = "story command dispatched"
                default:
                    ack["ok"] = false
                    ack["error"] = "unknown command: \(type.prefix(40))"
                }
                pendingAcks.append(ack)
                executed += 1
            }
        }
        if executed > 0 {
            followup = true
        }
        if pendingAcks.count > 100 {
            pendingAcks.removeFirst(pendingAcks.count - 100)
        }

        let now = Date().timeIntervalSince1970
        state.lastAt = now
        state.lastOk = true
        state.message = "ok"
        state.serverTime = doubleValue(obj["server_time"]) ?? 0
        state.configVersion = max(0, intValue(obj["config_version"]) ?? 0)
        state.configHash = stringValue(obj["config_hash"]) ?? ""
        state.configChanged = changed
        state.commands = executed
        state.deviceId = deviceId
        state.requestBytes = body.count
        state.responseBytes = data.count
        state.pendingAcks = pendingAcks.count
        state.running = false
        state.lastElapsedMs = Int((now - started) * 1000)
        savePrefs()
        DispatchQueue.main.async { [weak self] in
            self?.onSyncCompleted?()
        }
        return followup
    }

    private func httpPost(_ request: URLRequest) -> (Data?, URLResponse?, Error?) {
        let semaphore = DispatchSemaphore(value: 0)
        var data: Data?
        var response: URLResponse?
        var error: Error?
        let task = session.dataTask(with: request) { body, resp, err in
            data = body
            response = resp
            error = err
            semaphore.signal()
        }
        task.resume()
        if semaphore.wait(timeout: .now() + 25) == .timedOut {
            task.cancel()
            return (nil, nil, CloudSyncError("请求超时"))
        }
        return (data, response, error)
    }

    // MARK: - Status snapshot

    private func runtimeSnapshot() -> CloudRuntimeSnapshot {
        runtimeLock.lock()
        defer { runtimeLock.unlock() }
        return runtime
    }

    private func buildStatus(config: AppConfig) -> [String: Any] {
        let snap = runtimeSnapshot()
        let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled || snap.powerSave
        let thermal: Double
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: thermal = 35.0
        case .fair: thermal = 45.0
        case .serious: thermal = 60.0
        case .critical: thermal = 75.0
        @unknown default: thermal = 35.0
        }
        let lastAnswer: [String: Any]
        if snap.lastAnswerAt > 0 && !snap.lastAnswer.isEmpty {
            lastAnswer = [
                "time": formatTime(snap.lastAnswerAt),
                "source": "LLM",
                "question": String(snap.lastAnswerQuestion.prefix(160)),
                "answer": String(snap.lastAnswer.prefix(200))
            ]
        } else {
            lastAnswer = [:]
        }
        let power: [String: Any] = [
            "mode": lowPower ? "saver" : "performance",
            "battery_percent": snap.batteryPercent,
            "charging": snap.charging,
            "thermal_c": thermal,
            "wifi": true,
            "locked": false,
            "power_save": lowPower
        ]
        let usage = LlmClient.usageSnapshot()
        let cost: [String: Any] = [
            "llm_calls": snap.llmCalls,
            "scene_calls": 0,
            "cache_hits": snap.cacheHits,
            "rule_hits": snap.ruleHits,
            "prompt_tokens": usage.prompt,
            "completion_tokens": usage.completion,
            "tts_calls": snap.answerCount,
            "tts_chars": snap.ttsChars,
            "total_cost": 0.0
        ]
        let recap: [String: Any] = [
            "asks": snap.askCount,
            "answers": snap.answerCount,
            "low": 0,
            "queued": 0,
            "dropped": 0,
            "highlights": 0
        ]
        let eventSource: [String: Any] = [
            "mode": "ocr",
            "configured": 0,
            "connected": 0,
            "active_name": "",
            "active_platform": "",
            "active_account": ""
        ]
        let uptime = Int(max(0, Date().timeIntervalSince1970 - snap.startedAt))
        return [
            "running": snap.listening,
            "auto": true,
            "mute": !config.ttsEnabled,
            "platform": config.platform,
            "active_scene_id": "",
            "active_scene_name": "",
            "queue": 0,
            "scene_pool_ready": 0,
            "power": power,
            "cost": cost,
            "recap": recap,
            "compliance_pending": snap.compliancePending,
            "event_source": eventSource,
            "last_answer": lastAnswer,
            "uptime_sec": uptime,
            "music": [
                "enabled": config.musicEnabled,
                "current_track": snap.musicCurrentTrack,
                "cached_count": snap.musicCachedCount
            ],
            "story": [
                "enabled": snap.storyEnabled,
                "theme": snap.storyTheme,
                "current_title": snap.storyCurrentTitle,
                "segment_index": snap.storySegmentIndex,
                "segment_total": snap.storySegmentTotal,
                "phase": snap.storyPhase,
                "cache_count": snap.storyCacheCount,
                "played_count": snap.storyPlayedCount
            ]
        ]
    }

    private func appVersion() -> String {
        let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
        return (v?.isEmpty == false ? v! : "1.0.0")
    }

    private func formatTime(_ ts: TimeInterval) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm:ss"
        return formatter.string(from: Date(timeIntervalSince1970: ts))
    }
}

// MARK: - Remote config patch helpers

private func boolValue(_ value: Any?) -> Bool? {
    if let b = value as? Bool { return b }
    if let n = value as? NSNumber { return n.boolValue }
    if let s = value as? String {
        let lowered = s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if ["true", "1", "yes", "on"].contains(lowered) { return true }
        if ["false", "0", "no", "off"].contains(lowered) { return false }
    }
    return nil
}

private func intValue(_ value: Any?) -> Int? {
    if let n = value as? NSNumber { return n.intValue }
    if let i = value as? Int { return i }
    if let d = value as? Double { return Int(d) }
    if let s = value as? String { return Int(s.trimmingCharacters(in: .whitespacesAndNewlines)) }
    return nil
}

private func int64Value(_ value: Any?) -> Int64? {
    if let n = value as? NSNumber { return n.int64Value }
    if let i = value as? Int64 { return i }
    if let i = value as? Int { return Int64(i) }
    if let s = value as? String { return Int64(s.trimmingCharacters(in: .whitespacesAndNewlines)) }
    return nil
}

private func doubleValue(_ value: Any?) -> Double? {
    if let n = value as? NSNumber { return n.doubleValue }
    if let d = value as? Double { return d }
    if let i = value as? Int { return Double(i) }
    if let s = value as? String { return Double(s.trimmingCharacters(in: .whitespacesAndNewlines)) }
    return nil
}

private func stringValue(_ value: Any?) -> String? {
    if let s = value as? String { return s }
    if let n = value as? NSNumber { return n.stringValue }
    return nil
}

private func patchString(_ patch: [String: Any], _ keys: String...) -> String? {
    for key in keys {
        if let value = stringValue(patch[key]) { return value }
    }
    return nil
}

private func patchDouble(_ patch: [String: Any], _ keys: String...) -> Double? {
    for key in keys {
        if let value = doubleValue(patch[key]) { return value }
    }
    return nil
}

private func patchInt(_ patch: [String: Any], _ keys: String...) -> Int? {
    for key in keys {
        if let value = intValue(patch[key]) { return value }
    }
    return nil
}

private func patchBool(_ patch: [String: Any], _ keys: String...) -> Bool? {
    for key in keys {
        if let value = boolValue(patch[key]) { return value }
    }
    return nil
}

extension AppConfig {
    /// Apply a config patch from gz-ai-bc-server. Accepts the iOS AppConfig
    /// camelCase keys and the snake_case aliases used by the other clients.
    func applyingRemotePatch(_ patch: [String: Any]) -> AppConfig {
        var c = self
        if let v = patchString(patch, "llmBaseURL", "llm_base_url") {
            c.llmBaseURL = String(v.prefix(500))
        }
        if let v = patchString(patch, "llmModel", "llm_model") {
            c.llmModel = String(v.prefix(200))
        }
        if let v = patchString(patch, "llmAPIKey", "llm_api_key") {
            c.llmAPIKey = String(v.prefix(300))
        }
        if let v = patchString(patch, "systemPrompt", "system_prompt") {
            c.systemPrompt = String(v.prefix(4000))
        }
        // Multi-provider list (Android shape): derive the single iOS LLM
        // endpoint from the entry matching activeLlmId. Only apply when
        // the entry carries a complete baseUrl + apiKey, so a seed with
        // empty keys never blanks a locally working configuration.
        if let providers = patch["llmProviders"] as? [[String: Any]],
           !providers.isEmpty {
            let wanted = patchString(patch, "activeLlmId", "active_llm_id")
            let entry = providers.first { ($0["id"] as? String) == wanted }
                ?? providers.first { ($0["enabled"] as? Bool) == true }
            if let entry,
               let base = patchString(entry, "baseUrl", "base_url"),
               let key = patchString(entry, "apiKey", "api_key"),
               let model = patchString(entry, "model"),
               !base.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                c.llmBaseURL = String(base.prefix(500))
                c.llmAPIKey = String(key.prefix(300))
                c.llmModel = String(model.prefix(200))
            }
        }
        // Cloud bootstrap overrides: only non-empty values apply, so a
        // server config can rotate the URL/token but never clear a local one.
        if let v = patchString(patch, "cloudServerURL", "cloudServerUrl", "cloud_server_url") {
            let trimmed = v.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { c.cloudServerURL = String(trimmed.prefix(500)) }
        }
        if let v = patchString(patch, "cloudSyncToken", "cloud_sync_token") {
            let trimmed = v.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { c.cloudSyncToken = String(trimmed.prefix(300)) }
        }
        if let v = patchInt(patch, "cloudSyncIntervalSec", "cloud_sync_interval_sec") {
            c.cloudSyncIntervalSec = min(3600, max(60, v))
        }
        if let v = patchBool(patch, "cloudSyncEnabled", "cloud_sync_enabled") {
            c.cloudSyncEnabled = v
        }
        if let v = patchString(patch, "deviceId", "device_id") {
            let trimmed = v.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { c.deviceId = String(trimmed.prefix(128)) }
        }
        if let v = patchDouble(patch, "cropTop", "crop_top") {
            c.cropTop = min(0.98, max(0.0, v))
        }
        if let v = patchDouble(patch, "cropBottom", "crop_bottom") {
            c.cropBottom = min(1.0, max(0.02, v))
        }
        if let v = patchDouble(patch, "cropLeft", "crop_left") {
            c.cropLeft = min(0.98, max(0.0, v))
        }
        if let v = patchDouble(patch, "cropRight", "crop_right") {
            c.cropRight = min(1.0, max(0.02, v))
        }
        if c.cropBottom <= c.cropTop {
            c.cropBottom = min(1.0, c.cropTop + 0.05)
        }
        if let v = patchDouble(patch, "cooldownSeconds", "cooldown_seconds") {
            c.cooldownSeconds = min(600.0, max(1.0, v))
        }
        if let v = patchInt(patch, "maxTokens", "max_tokens") {
            c.maxTokens = min(4096, max(16, v))
        }
        if let v = patchDouble(patch, "temperature") {
            c.temperature = min(2.0, max(0.0, v))
        }
        if let v = patchDouble(patch, "ttsRate", "tts_rate") {
            c.ttsRate = Float(min(2.0, max(0.1, v)))
        }
        if let v = patchDouble(patch, "ocrInterval", "ocr_interval") {
            c.ocrInterval = min(10.0, max(0.2, v))
        }
        if let v = patchBool(patch, "ttsEnabled", "tts_enabled") {
            c.ttsEnabled = v
        }
        if let v = patchBool(patch, "musicEnabled", "music_enabled") {
            c.musicEnabled = v
        }
        if let v = patchDouble(patch, "musicVolume", "music_volume") {
            c.musicVolume = Float(min(1.0, max(0.0, v)))
        }
        if let v = patchString(patch, "platform") {
            let p = v.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if ["douyin", "kuaishou", "xiaohongshu"].contains(p) { c.platform = p }
        }
        if let v = patchString(patch, "deviceName", "device_name") {
            let name = v.trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty { c.deviceName = String(name.prefix(80)) }
        }
        if let v = patchBool(patch, "answerCacheEnabled", "answer_cache_enabled") {
            c.answerCacheEnabled = v
        }
        if let v = patchDouble(patch, "answerCacheSimilarity", "answer_cache_similarity") {
            c.answerCacheSimilarity = min(1.0, max(0.5, v))
        }
        if let v = patchBool(patch, "complianceEnabled", "compliance_enabled") {
            c.complianceEnabled = v
        }
        if let v = patchString(patch, "confirmMode", "confirm_mode") {
            let mode = v.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if ["off", "risky", "all"].contains(mode) { c.confirmMode = mode }
        }
        if let v = patchBool(patch, "giftAnnounceEnabled", "gift_announce_enabled") {
            c.giftAnnounceEnabled = v
        }
        if let raw = patch["bannedWords"] as? [Any] {
            let words = raw.compactMap { stringValue($0) }
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            if !words.isEmpty { c.bannedWords = Array(words.prefix(100)) }
        } else if let v = patchString(patch, "bannedWords", "banned_words") {
            let words = v.components(separatedBy: CharacterSet(charactersIn: ",，;；\n"))
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            if !words.isEmpty { c.bannedWords = Array(words.prefix(100)) }
        }
        if let raw = patch["replyRules"] as? [[String: Any]] {
            var rules: [ReplyRule] = []
            for entry in raw {
                guard let answer = patchString(entry, "answer"),
                      !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                var keywords: [String] = []
                if let arr = entry["keywords"] as? [Any] {
                    keywords = arr.compactMap { stringValue($0) }
                } else if let single = patchString(entry, "keywords", "keyword") {
                    keywords = single.components(separatedBy: CharacterSet(charactersIn: ",，;； "))
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                }
                keywords = keywords.filter { !$0.isEmpty }
                guard !keywords.isEmpty else { continue }
                rules.append(ReplyRule(
                    keywords: Array(keywords.prefix(20)),
                    answer: String(answer.prefix(300)),
                    enabled: patchBool(entry, "enabled") ?? true,
                    priority: patchInt(entry, "priority") ?? 100))
            }
            if !rules.isEmpty { c.replyRules = Array(rules.prefix(50)) }
        }
        if let v = patchBool(patch, "storyModeEnabled", "story_mode_enabled") {
            c.storyModeEnabled = v
        }
        if let v = patchString(patch, "storyTheme", "story_theme") {
            let theme = v.trimmingCharacters(in: .whitespacesAndNewlines)
            if !theme.isEmpty { c.storyTheme = String(theme.prefix(80)) }
        }
        if let raw = patch["storyThemes"] as? [Any] {
            let themes = raw.compactMap { stringValue($0) }
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            c.storyThemes = Array(themes.prefix(20))
        }
        if let v = patchString(patch, "storyStyle", "story_style") {
            let style = v.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if ["bedtime", "history", "joke", "science", "inspire", "custom"].contains(style) {
                c.storyStyle = style
            }
        }
        if let v = patchInt(patch, "storySegments", "story_segments") {
            c.storySegments = min(12, max(4, v))
        }
        if let v = patchInt(patch, "storySegmentSentences", "story_segment_sentences") {
            c.storySegmentSentences = min(4, max(2, v))
        }
        if let v = patchInt(patch, "storyGapSec", "story_gap_sec") {
            c.storyGapSec = min(120, max(10, v))
        }
        if let v = patchInt(patch, "storyCooldownSec", "story_cooldown_sec") {
            c.storyCooldownSec = min(120, max(0, v))
        }
        if let v = patchBool(patch, "storyIdleOnly", "story_idle_only") {
            c.storyIdleOnly = v
        }
        if let v = patchInt(patch, "storyIdleThresholdSec", "story_idle_threshold_sec") {
            c.storyIdleThresholdSec = min(120, max(5, v))
        }
        if let v = patchBool(patch, "storyPrefetchNext", "story_prefetch_next") {
            c.storyPrefetchNext = v
        }
        if let v = patchInt(patch, "storyCacheMax", "story_cache_max") {
            c.storyCacheMax = min(100, max(1, v))
        }
        if let v = patchInt(patch, "storyCacheTtlDays", "story_cache_ttl_days") {
            c.storyCacheTtlDays = min(30, max(1, v))
        }
        if let v = patchInt(patch, "storyDedupHours", "story_dedup_hours") {
            c.storyDedupHours = min(168, max(1, v))
        }
        if let v = patchInt(patch, "storyMaxPerHour", "story_max_per_hour") {
            c.storyMaxPerHour = max(0, v)
        }
        if let v = patchString(patch, "storyPromptTemplate", "story_prompt_template") {
            c.storyPromptTemplate = String(v.prefix(4000))
        }
        if let v = patchString(patch, "storyAudienceAge", "story_audience_age") {
            let age = v.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if ["child", "adult", "all"].contains(age) { c.storyAudienceAge = age }
        }
        return c
    }
}
