import Foundation

struct LlmResult {
    let text: String?
    let error: String?
}

/// Minimal OpenAI-compatible chat completions client. Works with cloud APIs
/// (DeepSeek / Qwen / OpenAI …) and LAN servers such as llama.cpp.
final class LlmClient {
    /// Cumulative token usage from successful responses, for the
    /// server status snapshot (mirrors Android's CostTracker).
    private static let usageLock = NSLock()
    private static var promptTokensTotal = 0
    private static var completionTokensTotal = 0

    static func usageSnapshot() -> (prompt: Int, completion: Int) {
        usageLock.lock()
        defer { usageLock.unlock() }
        return (promptTokensTotal, completionTokensTotal)
    }

    private static func recordUsage(_ obj: [String: Any]) {
        guard let usage = obj["usage"] as? [String: Any] else { return }
        let prompt = usage["prompt_tokens"] as? Int ?? 0
        let completion = usage["completion_tokens"] as? Int ?? 0
        guard prompt > 0 || completion > 0 else { return }
        usageLock.lock()
        promptTokensTotal += prompt
        completionTokensTotal += completion
        usageLock.unlock()
    }

    func ask(question: String, config: AppConfig) -> LlmResult {
        let result = chat(system: config.systemPrompt,
                          user: question,
                          temperature: config.temperature,
                          maxTokens: config.maxTokens,
                          timeout: 20,
                          config: config)
        guard let raw = result.text else { return result }
        let answer = LlmClient.cleanAnswer(raw)
        return answer.isEmpty ? LlmResult(text: nil, error: "LLM 返回为空")
                              : LlmResult(text: answer, error: nil)
    }

    /// Generic OpenAI-compatible chat completion, returning the raw
    /// assistant content (no answer cleaning / truncation). Story
    /// generation uses this with its own system prompt and larger
    /// token budget.
    func chat(system: String, user: String, temperature: Double,
              maxTokens: Int, timeout: TimeInterval = 20,
              config: AppConfig) -> LlmResult {
        let base = config.llmBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !base.isEmpty, let url = URL(string: base + "/chat/completions") else {
            return LlmResult(text: nil, error: "LLM 地址无效")
        }
        let apiKey = config.llmAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let model = config.llmModel.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty else { return LlmResult(text: nil, error: "模型名为空") }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !apiKey.isEmpty {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }

        let payload: [String: Any] = [
            "model": model,
            "messages": [
                ["role": "system", "content": system],
                ["role": "user", "content": user]
            ],
            "temperature": temperature,
            "max_tokens": maxTokens,
            "stream": false
        ]
        guard let body = try? JSONSerialization.data(withJSONObject: payload) else {
            return LlmResult(text: nil, error: "请求编码失败")
        }
        request.httpBody = body

        // One retry on transient failures only (network errors, 429 and
        // 5xx). Other 4xx and parse failures are not retried — a second
        // identical request would fail the same way.
        var lastResult = LlmResult(text: nil, error: "请求超时")
        for attempt in 0..<2 {
            let outcome = perform(request: request, timeout: timeout)
            switch outcome {
            case .success(let result):
                return result
            case .retryable(let result):
                lastResult = result
                if attempt == 0 { Thread.sleep(forTimeInterval: 0.5) }
            case .fatal(let result):
                return result
            }
        }
        return lastResult
    }

    private enum Attempt {
        case success(LlmResult)
        case retryable(LlmResult)
        case fatal(LlmResult)
    }

    private func perform(request: URLRequest, timeout: TimeInterval) -> Attempt {
        let semaphore = DispatchSemaphore(value: 0)
        var outcome: Attempt = .retryable(LlmResult(text: nil, error: "请求超时"))
        var finished = false
        let task = URLSession.shared.dataTask(with: request) { data, response, error in
            defer {
                finished = true
                semaphore.signal()
            }
            if let error = error {
                outcome = .retryable(LlmResult(text: nil, error: "网络错误: \(error.localizedDescription)"))
                return
            }
            guard let data = data else {
                outcome = .retryable(LlmResult(text: nil, error: "无响应"))
                return
            }
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                let text = String(data: data, encoding: .utf8) ?? ""
                let result = LlmResult(text: nil, error: "HTTP \(http.statusCode): \(text.prefix(120))")
                outcome = (http.statusCode == 429 || http.statusCode >= 500) ? .retryable(result) : .fatal(result)
                return
            }
            guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let choices = obj["choices"] as? [[String: Any]],
                  let message = choices.first?["message"] as? [String: Any],
                  let content = message["content"] as? String else {
                outcome = .fatal(LlmResult(text: nil, error: "响应解析失败"))
                return
            }
            LlmClient.recordUsage(obj)
            let answer = content.trimmingCharacters(in: .whitespacesAndNewlines)
            if answer.isEmpty {
                outcome = .fatal(LlmResult(text: nil, error: "LLM 返回为空"))
            } else {
                outcome = .success(LlmResult(text: answer, error: nil))
            }
        }
        task.resume()
        _ = semaphore.wait(timeout: .now() + timeout + 5)
        if !finished {
            task.cancel()
            return .retryable(LlmResult(text: nil, error: "请求超时"))
        }
        return outcome
    }

    static func cleanAnswer(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["答：", "答:", "回答：", "回答:"] where s.hasPrefix(prefix) {
            s = String(s.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if s.count >= 2 && s.hasPrefix("\"") && s.hasSuffix("\"") {
            s = String(s.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        // Keep spoken answers reasonably short.
        if s.count > 160 {
            s = String(s.prefix(160))
        }
        return s
    }
}
