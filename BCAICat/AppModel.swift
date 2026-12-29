import Foundation
import Combine
import UIKit

@MainActor
final class AppModel: ObservableObject {
    @Published var config: AppConfig = AppConfig()
    @Published var listening = false
    @Published var status = PipelineStatus()
    @Published var recentAnswers: [AnswerItem] = []
    @Published var savedNotice = ""
    @Published var isSpeaking = false
    @Published var cloudSync = CloudSyncState()
    @Published var micInjection = MicInjectionStatus()
    @Published var musicNowPlaying = ""
    @Published var musicCachedCount = 0
    @Published var pendingConfirmations: [ComplianceManager.PendingConfirmation] = []
    @Published var story = StoryPlayer.Snapshot()

    private let speech = SpeechService()
    private lazy var music = MusicService(speech: speech)
    private let server = LocalServer()
    private let qa = QAService()
    private let storyPlayer = StoryPlayer()
    private let entryAnnouncer = EntryAnnouncer()
    private let giftAnnouncer = GiftAnnouncer()
    private let compliance = ComplianceManager()
    private let cloud = CloudSyncService()
    private var bootstrapped = false
    private var activeObserver: NSObjectProtocol?
    private var lastQuestionAt: TimeInterval = 0
    private var askCount = 0
    private var answerCount = 0
    private var llmCount = 0
    private var cacheHitCount = 0
    private var ruleHitCount = 0
    private var ttsChars = 0
    private let startedAt = Date().timeIntervalSince1970

    func bootstrap() {
        guard !bootstrapped else { return }
        bootstrapped = true
        config = AppConfigStore.load()
        var identityChanged = false
        if config.deviceId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            config.deviceId = UUID().uuidString.lowercased()
            identityChanged = true
        }
        if config.deviceName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let name = UIDevice.current.name.trimmingCharacters(in: .whitespacesAndNewlines)
            config.deviceName = name.isEmpty ? "iPhone" : String(name.prefix(80))
            identityChanged = true
        }
        if identityChanged {
            AppConfigStore.save(config)
        }
        speech.onSpeakingChanged = { [weak self] speaking in
            Task { @MainActor in
                self?.isSpeaking = speaking
                self?.pushRuntime()
            }
        }
        speech.onInjectionStatusChanged = { [weak self] status in
            Task { @MainActor in
                self?.micInjection = status
            }
        }
        activeObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.refreshMicInjection()
            }
        }

        server.configProvider = { AppConfigStore.load() }
        server.onOCR = { [weak self] lines in
            let text = lines.joined(separator: "\n")
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                self.status.extensionRunning = true
                self.status.updatedAt = Date().timeIntervalSince1970
                self.status.lastOCR = String(text.prefix(400))
                if let name = self.entryAnnouncer.handle(lines: lines), self.config.ttsEnabled {
                    self.speech.speak("欢迎\(name)回来", rate: self.config.ttsRate)
                }
                if self.config.giftAnnounceEnabled, self.config.ttsEnabled,
                   let announcement = self.giftAnnouncer.handle(lines: lines) {
                    self.speech.speak(announcement, rate: self.config.ttsRate)
                }
                if !lines.isEmpty {
                    self.qa.handle(lines: lines)
                }
                self.pushRuntime()
            }
        }

        qa.onQuestion = { [weak self] question in
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                self.askCount += 1
                self.lastQuestionAt = Date().timeIntervalSince1970
                self.status.lastQuestion = question
                self.pushRuntime()
            }
        }

        // Story mode: segment speech goes through the same compliance
        // gate as QA answers (per segment); whole stories are
        // sanitized once at generation time.
        storyPlayer.configProvider = { AppConfigStore.load() }
        storyPlayer.isSpeaking = { [weak self] in self?.isSpeaking ?? false }
        storyPlayer.lastQuestionAt = { [weak self] in self?.lastQuestionAt ?? 0 }
        storyPlayer.isListening = { [weak self] in self?.listening ?? false }
        storyPlayer.onSegment = { [weak self] segment, title in
            Task { @MainActor [weak self] in
                self?.speakStorySegment(segment, title: title)
            }
        }
        storyPlayer.onStateChanged = { [weak self] in
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                self.story = self.storyPlayer.snapshot
                self.pushRuntime()
            }
        }
        storyPlayer.sanitizeStory = { [weak self] segments in
            guard let self = self else { return nil }
            switch self.compliance.check(text: segments.joined(separator: "\n"),
                                         config: self.config) {
            case .pass: return segments
            case .rewrite:
                // Re-apply the rewrite per segment so each spoken
                // segment stays clean without re-splitting.
                let banned = self.config.bannedWords
                return segments.map { ComplianceManager.rewrite($0, banned: banned) }
                    .filter { !$0.isEmpty }
            case .pending: return nil
            }
        }
        qa.onAnswer = { [weak self] question, answer, source in
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                self.answerCount += 1
                switch source {
                case "llm": self.llmCount += 1
                case "cache": self.cacheHitCount += 1
                case "rule": self.ruleHitCount += 1
                default: break
                }
                self.status.lastAnswer = answer
                self.status.lastError = ""
                self.status.updatedAt = Date().timeIntervalSince1970
                self.status.extensionRunning = true
                self.appendRecent(AnswerItem(createdAt: Date().timeIntervalSince1970, question: question, answer: answer))
                self.speakAnswer(question: question, answer: answer)
                self.pushRuntime()
            }
        }
        qa.onError = { [weak self] message in
            Task { @MainActor [weak self] in
                self?.status.lastError = message
                self?.pushRuntime()
            }
        }

        // gz-ai-bc-server cloud sync (status report + remote config + commands).
        cloud.onStateChanged = { [weak self] state in
            Task { @MainActor [weak self] in
                self?.cloudSync = state
            }
        }
        cloud.onConfigUpdated = { [weak self] newConfig in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.config = newConfig
                self.syncMusicState()
                self.storyPlayer.noteConfigChanged()
            }
        }
        cloud.onSyncCompleted = { [weak self] in
            Task { @MainActor [weak self] in
                self?.music.refresh(config: self?.config ?? AppConfig())
            }
        }
        music.onStateChanged = { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.musicNowPlaying = self.music.currentTitle
                self.musicCachedCount = self.music.cachedCount
                self.pushRuntime()
            }
        }
        if config.musicEnabled {
            music.start(config: config)
        }
        cloud.onReload = { [weak self] in
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                self.qa.reset()
                self.speech.stopSpeaking()
                self.storyPlayer.stop()
                self.pushRuntime()
            }
        }
        cloud.onClearSession = { [weak self] in
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                self.qa.reset()
                self.storyPlayer.stop()
                self.recentAnswers.removeAll()
                self.pendingConfirmations.removeAll()
                self.status.lastQuestion = ""
                self.status.lastAnswer = ""
                self.pushRuntime()
            }
        }
        cloud.onStoryCommand = { [weak self] type, payload in
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                switch type {
                case "start_story":
                    self.config.storyModeEnabled = true
                    AppConfigStore.save(self.config)
                    self.storyPlayer.start()
                case "stop_story":
                    self.config.storyModeEnabled = false
                    AppConfigStore.save(self.config)
                    self.storyPlayer.stop()
                case "next_story":
                    self.storyPlayer.nextStory()
                case "set_story_theme":
                    if let theme = payload["theme"] as? String,
                       !theme.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        self.config.storyTheme = String(theme.prefix(80))
                        AppConfigStore.save(self.config)
                        self.storyPlayer.noteConfigChanged()
                    }
                default:
                    break
                }
                self.pushRuntime()
            }
        }
        refreshMicInjection()
        pushRuntime()
        cloud.start()
        server.start()
    }

    func saveConfig() {
        AppConfigStore.save(config)
        syncMusicState()
        storyPlayer.noteConfigChanged()
        cloud.onSettingsChanged()
        pushRuntime()
        savedNotice = "已保存"
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            Task { @MainActor in
                if self?.savedNotice == "已保存" { self?.savedNotice = "" }
            }
        }
    }

    /// Independent background-music switch: start/stop immediately,
    /// regardless of listening state.
    func setMusicEnabled(_ enabled: Bool) {
        config.musicEnabled = enabled
        AppConfigStore.save(config)
        syncMusicState()
        pushRuntime()
    }

    func setMusicVolume(_ value: Float) {
        config.musicVolume = value
        AppConfigStore.save(config)
        music.setVolume(value)
    }

    /// Story-mode switch: takes effect immediately (starts at the
    /// next story boundary when enabling, stops at the current
    /// segment boundary when disabling).
    func nextStory() {
        guard config.storyModeEnabled else { return }
        storyPlayer.nextStory()
    }

    func setStoryEnabled(_ enabled: Bool) {
        config.storyModeEnabled = enabled
        AppConfigStore.save(config)
        if enabled {
            storyPlayer.start()
        } else {
            storyPlayer.stop()
        }
        pushRuntime()
    }

    private func syncMusicState() {
        if config.musicEnabled {
            music.start(config: config)
        } else {
            music.stop()
        }
        musicNowPlaying = music.currentTitle
        musicCachedCount = music.cachedCount
    }

    func toggleListening() {
        if listening {
            speech.stopKeepAlive(deactivateSession: !config.musicEnabled)
            listening = false
            storyPlayer.stop()
        } else {
            AppConfigStore.save(config)
            cloud.onSettingsChanged()
            speech.startKeepAlive()
            listening = true
            speech.refreshInjectionStatus(autoEnable: true)
            if config.storyModeEnabled {
                storyPlayer.start()
            }
        }
        pushRuntime()
    }

    func refreshMicInjection() {
        speech.refreshInjectionStatus(autoEnable: true)
    }

    func cloudSyncNow() {
        cloud.requestSyncNow()
    }

    func testSpeak() {
        speech.speak("你好，我是直播助聊助手。", rate: config.ttsRate)
    }

    func speechStop() {
        speech.stopSpeaking()
    }

    /// Compliance-gated speaking for QA answers: pass speaks as-is,
    /// rewrite speaks the cleaned text, pending queues for approval.
    private func speakAnswer(question: String, answer: String) {
        guard config.ttsEnabled else { return }
        switch compliance.check(text: answer, config: config) {
        case .pass:
            ttsChars += answer.count
            speech.speak(answer, rate: config.ttsRate)
        case .rewrite(let cleaned):
            if !cleaned.isEmpty {
                ttsChars += cleaned.count
                speech.speak(cleaned, rate: config.ttsRate)
            }
        case .pending:
            if pendingConfirmations.count < 20 {
                pendingConfirmations.append(ComplianceManager.PendingConfirmation(question: question, answer: answer))
            }
        }
    }

    /// Compliance-gated speaking for one story segment. Unlike QA
    /// answers, a pending segment is skipped (not queued) — the
    /// story continues with the next segment.
    private func speakStorySegment(_ segment: String, title: String) {
        guard config.ttsEnabled else { return }
        switch compliance.check(text: segment, config: config) {
        case .pass:
            ttsChars += segment.count
            speech.speak(segment, rate: config.ttsRate)
        case .rewrite(let cleaned):
            if !cleaned.isEmpty {
                ttsChars += cleaned.count
                speech.speak(cleaned, rate: config.ttsRate)
            }
        case .pending:
            break
        }
        _ = title
    }

    func approveConfirmation(id: UUID) {
        guard let idx = pendingConfirmations.firstIndex(where: { $0.id == id }) else { return }
        let item = pendingConfirmations.remove(at: idx)
        compliance.audit(kind: "answer", action: "confirm_approve", text: item.answer)
        if config.ttsEnabled {
            ttsChars += item.answer.count
            speech.speak(item.answer, rate: config.ttsRate)
        }
        pushRuntime()
    }

    func rejectConfirmation(id: UUID) {
        guard let idx = pendingConfirmations.firstIndex(where: { $0.id == id }) else { return }
        let item = pendingConfirmations.remove(at: idx)
        compliance.audit(kind: "answer", action: "confirm_reject", text: item.answer)
        pushRuntime()
    }

    func clearRecent() {
        recentAnswers.removeAll()
        pushRuntime()
    }

    func extensionActive() -> Bool {
        status.extensionRunning && Date().timeIntervalSince1970 - status.updatedAt < 8
    }

    private func pushRuntime() {
        var snapshot = CloudRuntimeSnapshot()
        snapshot.listening = listening
        snapshot.extensionRunning = extensionActive()
        snapshot.lastOCR = status.lastOCR
        snapshot.lastQuestion = status.lastQuestion
        snapshot.lastAnswer = status.lastAnswer
        snapshot.lastError = status.lastError
        snapshot.isSpeaking = isSpeaking
        snapshot.askCount = askCount
        snapshot.answerCount = answerCount
        snapshot.llmCalls = llmCount
        snapshot.cacheHits = cacheHitCount
        snapshot.ruleHits = ruleHitCount
        snapshot.ttsChars = ttsChars
        snapshot.compliancePending = pendingConfirmations.count
        snapshot.lastAnswerAt = recentAnswers.last?.createdAt ?? 0
        snapshot.lastAnswerQuestion = recentAnswers.last?.question ?? ""
        snapshot.batteryPercent = currentBatteryPercent()
        snapshot.charging = currentCharging()
        snapshot.powerSave = ProcessInfo.processInfo.isLowPowerModeEnabled
        snapshot.musicEnabled = config.musicEnabled
        snapshot.musicCurrentTrack = music.currentTitle
        snapshot.musicCachedCount = music.cachedCount
        snapshot.storyEnabled = storyPlayer.snapshot.enabled
        snapshot.storyTheme = storyPlayer.snapshot.theme
        snapshot.storyCurrentTitle = storyPlayer.snapshot.currentTitle
        snapshot.storySegmentIndex = storyPlayer.snapshot.segmentIndex
        snapshot.storySegmentTotal = storyPlayer.snapshot.segmentTotal
        snapshot.storyPhase = String(describing: storyPlayer.snapshot.phase)
        snapshot.storyCacheCount = storyPlayer.snapshot.cacheCount
        snapshot.storyPlayedCount = storyPlayer.snapshot.playedCount
        snapshot.startedAt = startedAt
        cloud.updateRuntime(snapshot)
    }

    private func currentBatteryPercent() -> Int {
        let device = UIDevice.current
        if !device.isBatteryMonitoringEnabled {
            device.isBatteryMonitoringEnabled = true
        }
        let level = device.batteryLevel
        if level < 0 { return 100 }
        return max(0, min(100, Int((level * 100.0).rounded())))
    }

    private func currentCharging() -> Bool {
        let state = UIDevice.current.batteryState
        return state == .charging || state == .full
    }

    private func appendRecent(_ item: AnswerItem) {
        recentAnswers.append(item)
        if recentAnswers.count > 20 {
            recentAnswers.removeFirst(recentAnswers.count - 20)
        }
    }
}
