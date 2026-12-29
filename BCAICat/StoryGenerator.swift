import Foundation

/// Generates one whole story from the LLM: a single chat call returns
/// JSON `{"title": "...", "segments": ["段1（2–4句）", ...]}`.
/// Parsing falls back to sentence-splitting plain text; a result with
/// no usable segments is an error and must never be cached.
///
/// Story generation must run off the main thread (blocking LLM call).
enum StoryGenerator {
    enum Failure: Error {
        case message(String)

        var message: String {
            switch self {
            case .message(let text): return text
            }
        }
    }

    static func generate(theme: String, config: AppConfig) -> Result<(title: String, segments: [String]), Failure> {
        let system = prompt(config: config, theme: theme)
        let user = "主题：\(theme)\n请生成一个完整的故事。"
        let maxTokens = min(4096, max(512, config.storySegments * config.storySegmentSentences * 80))
        let result = LlmClient().chat(system: system, user: user,
                                      temperature: min(1.2, max(0.4, config.temperature + 0.3)),
                                      maxTokens: maxTokens, timeout: 45, config: config)
        guard let raw = result.text, !raw.isEmpty else {
            return .failure(.message(result.error ?? "故事生成失败"))
        }
        guard let parsed = parse(raw, config: config) else {
            return .failure(.message("故事格式解析失败"))
        }
        return .success(parsed)
    }

    /// Built-in template when `storyPromptTemplate` is empty. A custom
    /// template may use the placeholders {theme} {style} {segments}
    /// {sentences} {audience}.
    static func prompt(config: AppConfig, theme: String) -> String {
        let audience: String
        switch config.storyAudienceAge {
        case "child": audience = "儿童（3–8岁），语言简单温柔，完全避免恐怖、暴力、惊吓情节"
        case "adult": audience = "成年人，节奏和情感都可以更丰富"
        default: audience = "大众观众，通俗易懂"
        }
        let styleName: String
        switch config.storyStyle {
        case "history": styleName = "历史小故事，讲一个真实或传说的历史人物/事件"
        case "joke": styleName = "幽默搞笑小故事"
        case "science": styleName = "科普小故事，讲一个有趣的科学现象"
        case "inspire": styleName = "励志小故事，有正能量但不说教"
        case "custom": styleName = "按主题自由发挥"
        default: styleName = "睡前小故事，温柔舒缓、适合睡前听"
        }
        let template = config.storyPromptTemplate.trimmingCharacters(in: .whitespacesAndNewlines)
        if !template.isEmpty {
            return template
                .replacingOccurrences(of: "{theme}", with: theme)
                .replacingOccurrences(of: "{style}", with: styleName)
                .replacingOccurrences(of: "{segments}", with: "\(config.storySegments)")
                .replacingOccurrences(of: "{sentences}", with: "\(config.storySegmentSentences)")
                .replacingOccurrences(of: "{audience}", with: audience)
        }
        return """
        你是一个中文直播间讲故事的助手。请写一个\(styleName)，主题由用户在下一条消息给出。
        受众：\(audience)。要求：口语化、适合语音播报；不编造价格、库存、功效；不使用任何违禁或低俗词汇；故事要有开头、过程和结尾，情节连贯。
        严格只输出 JSON，不要任何解释或代码围栏：{"title":"标题","segments":["第一段","第二段",...]}
        共 \(config.storySegments) 段，每段 \(config.storySegmentSentences) 句，每句简短。
        """
    }

    static func parse(_ raw: String, config: AppConfig) -> (title: String, segments: [String])? {
        if let json = parseJSON(raw) {
            let segments = json.segments
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            guard segments.count >= 2, segments.count <= 20,
                  segments.joined(separator: "").count <= 3000 else { return nil }
            let title = json.title.trimmingCharacters(in: .whitespacesAndNewlines)
            return (title.isEmpty ? "小故事" : String(title.prefix(40)), segments)
        }
        // Fallback: split plain text into sentences, group by the
        // configured sentences-per-segment.
        let sentences = splitSentences(raw)
        guard sentences.count >= 2 else { return nil }
        let per = max(1, config.storySegmentSentences)
        var segments: [String] = []
        var current: [String] = []
        for sentence in sentences {
            current.append(sentence)
            if current.count >= per {
                segments.append(current.joined(separator: ""))
                current.removeAll()
            }
        }
        if !current.isEmpty && !segments.isEmpty {
            segments[segments.count - 1] += current.joined(separator: "")
        } else if !current.isEmpty {
            segments.append(current.joined(separator: ""))
        }
        guard segments.count >= 2 && segments.joined(separator: "").count <= 3000 else { return nil }
        return ("小故事", segments)
    }

    private struct StoryJSON: Decodable {
        let title: String
        let segments: [String]
    }

    private static func parseJSON(_ raw: String) -> StoryJSON? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("```") {
            text = text.replacingOccurrences(of: "```json", with: "")
                       .replacingOccurrences(of: "```", with: "")
               .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard let first = text.firstIndex(of: "{"), let last = text.lastIndex(of: "}"), first <= last else { return nil }
        guard let data = text[first...last].data(using: .utf8),
              let decoded = try? JSONDecoder().decode(StoryJSON.self, from: data) else { return nil }
        return decoded
    }

    private static func splitSentences(_ text: String) -> [String] {
        var sentences: [String] = []
        var current = ""
        for ch in text {
            current.append(ch)
            if "。！？!?；;".contains(ch) {
                let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { sentences.append(trimmed) }
                current = ""
            }
        }
        let tail = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if !tail.isEmpty { sentences.append(tail) }
        return sentences
    }
}
