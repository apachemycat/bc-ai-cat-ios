import Foundation
import Combine

@MainActor
final class AppModel: ObservableObject {
    @Published var config: AppConfig = AppConfig()
    @Published var listening = false
    @Published var status = PipelineStatus()
    @Published var recentAnswers: [AnswerItem] = []
    @Published var savedNotice = ""
    @Published var isSpeaking = false

    private let speech = SpeechService()
    private var timer: Timer?
    private var pollingStarted = false

    func bootstrap() {
        config = ConfigStore.load()
        status = ConfigStore.loadStatus()
        speech.onSpeakingChanged = { [weak self] speaking in
            Task { @MainActor in self?.isSpeaking = speaking }
        }
        startPolling()
    }

    func saveConfig() {
        ConfigStore.save(config)
        savedNotice = "已保存"
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            Task { @MainActor in
                if self?.savedNotice == "已保存" { self?.savedNotice = "" }
            }
        }
    }

    func toggleListening() {
        if listening {
            speech.stopKeepAlive()
            listening = false
        } else {
            ConfigStore.save(config)
            speech.startKeepAlive()
            listening = true
        }
    }

    func testSpeak() {
        speech.speak("你好，我是直播助聊助手。", rate: config.ttsRate)
    }

    func speechStop() {
        speech.stopSpeaking()
    }

    func clearRecent() {
        recentAnswers.removeAll()
    }

    func extensionActive() -> Bool {
        status.extensionRunning && Date().timeIntervalSince1970 - status.updatedAt < 8
    }

    private func startPolling() {
        guard !pollingStarted else { return }
        pollingStarted = true
        let timer = Timer(timeInterval: 0.35, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.poll() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func poll() {
        status = ConfigStore.loadStatus()
        let items = Outbox.pending()
        guard !items.isEmpty else { return }
        if listening {
            let now = Date().timeIntervalSince1970
            for item in items {
                Outbox.remove(id: item.id)
                appendRecent(item)
                if now - item.createdAt > 25 { continue }
                if config.ttsEnabled {
                    speech.speak(item.answer, rate: config.ttsRate)
                }
            }
        } else {
            let known = Set(recentAnswers.map { $0.id })
            for item in items where !known.contains(item.id) {
                appendRecent(item)
            }
        }
    }

    private func appendRecent(_ item: AnswerItem) {
        if recentAnswers.contains(where: { $0.id == item.id }) { return }
        recentAnswers.append(item)
        if recentAnswers.count > 20 {
            recentAnswers.removeFirst(recentAnswers.count - 20)
        }
    }
}
