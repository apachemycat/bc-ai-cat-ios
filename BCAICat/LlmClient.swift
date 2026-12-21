import Foundation

struct LlmResult {
    let text: String?
    let error: String?
}

/// Minimal OpenAI-compatible chat completions client. Works with cloud APIs
/// (DeepSeek / Qwen / OpenAI …) and LAN servers such as llama.cpp.
final class LlmClient {
    func ask(question: String, config: AppConfig) -> LlmResult {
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
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !apiKey.isEmpty {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }

        let payload: [String: Any] = [
            "model": model,
            "messages": [
                ["role": "system", "content": config.systemPrompt],
                ["role": "user", "content": question]
            ],
            "temperature": config.temperature,
            "max_tokens": config.maxTokens,
            "stream": false
        ]
        guard let body = try? JSONSerialization.data(withJSONObject: payload) else {
            return LlmResult(text: nil, error: "请求编码失败")
        }
        request.httpBody = body

        let semaphore = DispatchSemaphore(value: 0)
        var result = LlmResult(text: nil, error: "请求超时")
        var finished = false
        let task = URLSession.shared.dataTask(with: request) { data, response, error in
            defer {
                finished = true
                semaphore.signal()
            }
            if let error = error {
                result = LlmResult(text: nil, error: "网络错误: \(error.localizedDescription)")
                return
            }
            guard let data = data else {
                result = LlmResult(text: nil, error: "无响应")
                return
            }
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                let text = String(data: data, encoding: .utf8) ?? ""
                result = LlmResult(text: nil, error: "HTTP \(http.statusCode): \(text.prefix(120))")
                return
            }
            guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let choices = obj["choices"] as? [[String: Any]],
                  let message = choices.first?["message"] as? [String: Any],
                  let content = message["content"] as? String else {
                result = LlmResult(text: nil, error: "响应解析失败")
                return
            }
            let answer = LlmClient.cleanAnswer(content)
            if answer.isEmpty {
                result = LlmResult(text: nil, error: "LLM 返回为空")
            } else {
                result = LlmResult(text: answer, error: nil)
            }
        }
        task.resume()
        _ = semaphore.wait(timeout: .now() + 25)
        if !finished {
            task.cancel()
            return LlmResult(text: nil, error: "请求超时")
        }
        return result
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
