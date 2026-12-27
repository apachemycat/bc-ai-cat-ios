import Foundation

/// Runs question detection + answer resolution on a background queue.
/// One request at a time; frames arriving while the LLM is busy are not
/// dropped — only the latest frame is kept and processed as soon as the
/// current call finishes, so a question that scrolls in during a slow
/// call is not lost.
///
/// Answer resolution order: keyword reply rules, then the persistent
/// answer cache, then the LLM. LLM failures fall back to a neutral
/// line so the room never goes silent.
final class QAService {
    var onQuestion: ((String) -> Void)?
    /// source: "rule" | "cache" | "llm" | "fallback"
    var onAnswer: ((String, String, String) -> Void)?
    var onError: ((String) -> Void)?

    private let queue = DispatchQueue(label: "com.bcaicat.qa", qos: .utility)
    private let lock = NSLock()
    private let pipeline = QuestionPipeline()
    private let llm = LlmClient()
    private let cache = AnswerCacheStore()
    private var busy = false
    private var pending: [String]?

    func reset() {
        queue.async { [weak self] in
            self?.pipeline.reset()
        }
    }

    func handle(lines: [String]) {
        lock.lock()
        if busy {
            pending = lines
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
                let next = self.pending
                self.pending = nil
                self.lock.unlock()
                if let next = next {
                    self.handle(lines: next)
                }
            }
            let config = AppConfigStore.load()
            guard let candidate = self.pipeline.pickQuestion(from: lines, config: config) else { return }
            let question = candidate.content
            DispatchQueue.main.async { self.onQuestion?(question) }

            if let ruleAnswer = ReplyRuleEngine.match(question, rules: config.replyRules) {
                DispatchQueue.main.async { self.onAnswer?(question, ruleAnswer, "rule") }
                return
            }
            if config.answerCacheEnabled,
               let cached = self.cache.lookup(question, similarity: config.answerCacheSimilarity) {
                DispatchQueue.main.async { self.onAnswer?(question, cached, "cache") }
                return
            }
            let result = self.llm.ask(question: question, config: config)
            if let answer = result.text, !answer.isEmpty {
                self.cache.record(question: question, answer: answer)
                DispatchQueue.main.async { self.onAnswer?(question, answer, "llm") }
            } else {
                // Neutral fallback: keep the room responsive without
                // fabricating prices, stock or product facts.
                DispatchQueue.main.async {
                    self.onAnswer?(question, "这个问题主播稍后亲自回答，谢谢大家的支持！", "fallback")
                }
            }
        }
    }
}
