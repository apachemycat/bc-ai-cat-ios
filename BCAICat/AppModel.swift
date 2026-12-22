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
    private let server = LocalServer()
    private let qa = QAService()
    private let entryAnnouncer = EntryAnnouncer()
    private var bootstrapped = false

    func bootstrap() {
        guard !bootstrapped else { return }
        bootstrapped = true
        config = AppConfigStore.load()
        speech.onSpeakingChanged = { [weak self] speaking in
            Task { @MainActor in self?.isSpeaking = speaking }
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
                if !lines.isEmpty {
                    self.qa.handle(lines: lines)
                }
            }
        }

        qa.onQuestion = { [weak self] question in
            Task { @MainActor [weak self] in
                self?.status.lastQuestion = question
            }
        }
        qa.onAnswer = { [weak self] question, answer in
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                self.status.lastAnswer = answer
                self.status.lastError = ""
                self.status.updatedAt = Date().timeIntervalSince1970
                self.status.extensionRunning = true
                self.appendRecent(AnswerItem(createdAt: Date().timeIntervalSince1970, question: question, answer: answer))
                if self.config.ttsEnabled {
                    self.speech.speak(answer, rate: self.config.ttsRate)
                }
            }
        }
        qa.onError = { [weak self] message in
            Task { @MainActor [weak self] in
                self?.status.lastError = message
            }
        }
        server.start()
    }

    func saveConfig() {
        AppConfigStore.save(config)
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
            AppConfigStore.save(config)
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

    private func appendRecent(_ item: AnswerItem) {
        recentAnswers.append(item)
        if recentAnswers.count > 20 {
            recentAnswers.removeFirst(recentAnswers.count - 20)
        }
    }
}
