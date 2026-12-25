import Foundation

/// Runs question detection + LLM calls on a background queue. One request at a
/// time; frames arriving while the LLM is busy are dropped.
final class QAService {
    var onQuestion: ((String) -> Void)?
    var onAnswer: ((String, String) -> Void)?
    var onError: ((String) -> Void)?

    private let queue = DispatchQueue(label: "com.bcaicat.qa", qos: .utility)
    private let lock = NSLock()
    private let pipeline = QuestionPipeline()
    private let llm = LlmClient()
    private var busy = false

    func reset() {
        queue.async { [weak self] in
            self?.pipeline.reset()
        }
    }

    func handle(lines: [String]) {
        lock.lock()
        if busy {
            lock.unlock()
            return
        }
        busy = true
        lock.unlock()

        queue.async { [weak self] in
            guard let self = self else { return }
            defer {
                self.lock.lock()
                self.busy = false
                self.lock.unlock()
            }
            let config = AppConfigStore.load()
            guard let candidate = self.pipeline.pickQuestion(from: lines, config: config) else { return }
            let question = candidate.content
            DispatchQueue.main.async { self.onQuestion?(question) }
            let result = self.llm.ask(question: question, config: config)
            if let answer = result.text, !answer.isEmpty {
                DispatchQueue.main.async { self.onAnswer?(question, answer) }
            } else {
                let message = result.error ?? "LLM 调用失败"
                DispatchQueue.main.async { self.onError?(message) }
            }
        }
    }
}
