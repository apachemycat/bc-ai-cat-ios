import Foundation

/// Shared between the host app and the Broadcast Upload Extension.
/// No App Group / special entitlement is needed: the extension fetches the
/// crop config and posts OCR lines over 127.0.0.1.
struct AppConfig: Codable, Equatable {
    var llmBaseURL: String
    var llmModel: String
    var llmAPIKey: String
    var systemPrompt: String
    var cropTop: Double
    var cropBottom: Double
    var cropLeft: Double
    var cropRight: Double
    var cooldownSeconds: Double
    var maxTokens: Int
    var temperature: Double
    var ttsRate: Float
    var ocrInterval: Double
    var ttsEnabled: Bool

    static let defaultSystemPrompt = "你是一个中文直播间助聊助手。用简短、口语化、友好的中文回答观众的问题，控制在 40 字以内，直接给答案，不要重复问题，不要编造价格或库存。"

    init() {
        llmBaseURL = "https://api.deepseek.com/v1"
        llmModel = "deepseek-chat"
        llmAPIKey = ""
        systemPrompt = AppConfig.defaultSystemPrompt
        cropTop = 0.52
        cropBottom = 0.95
        cropLeft = 0.0
        cropRight = 0.92
        cooldownSeconds = 30.0
        maxTokens = 120
        temperature = 0.4
        ttsRate = 0.52
        ocrInterval = 1.0
        ttsEnabled = true
    }

    enum CodingKeys: String, CodingKey {
        case llmBaseURL, llmModel, llmAPIKey, systemPrompt
        case cropTop, cropBottom, cropLeft, cropRight
        case cooldownSeconds, maxTokens, temperature, ttsRate, ocrInterval, ttsEnabled
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AppConfig()
        llmBaseURL = try c.decodeIfPresent(String.self, forKey: .llmBaseURL) ?? d.llmBaseURL
        llmModel = try c.decodeIfPresent(String.self, forKey: .llmModel) ?? d.llmModel
        llmAPIKey = try c.decodeIfPresent(String.self, forKey: .llmAPIKey) ?? d.llmAPIKey
        systemPrompt = try c.decodeIfPresent(String.self, forKey: .systemPrompt) ?? d.systemPrompt
        cropTop = try c.decodeIfPresent(Double.self, forKey: .cropTop) ?? d.cropTop
        cropBottom = try c.decodeIfPresent(Double.self, forKey: .cropBottom) ?? d.cropBottom
        cropLeft = try c.decodeIfPresent(Double.self, forKey: .cropLeft) ?? d.cropLeft
        cropRight = try c.decodeIfPresent(Double.self, forKey: .cropRight) ?? d.cropRight
        cooldownSeconds = try c.decodeIfPresent(Double.self, forKey: .cooldownSeconds) ?? d.cooldownSeconds
        maxTokens = try c.decodeIfPresent(Int.self, forKey: .maxTokens) ?? d.maxTokens
        temperature = try c.decodeIfPresent(Double.self, forKey: .temperature) ?? d.temperature
        ttsRate = try c.decodeIfPresent(Float.self, forKey: .ttsRate) ?? d.ttsRate
        ocrInterval = try c.decodeIfPresent(Double.self, forKey: .ocrInterval) ?? d.ocrInterval
        ttsEnabled = try c.decodeIfPresent(Bool.self, forKey: .ttsEnabled) ?? d.ttsEnabled
    }
}

/// Payload posted by the broadcast extension to the host app on 127.0.0.1.
struct OcrPayload: Codable {
    let lines: [String]
}

/// In-memory status shown by the host app UI (not persisted).
struct PipelineStatus: Equatable {
    var extensionRunning: Bool = false
    var updatedAt: Double = 0
    var lastOCR: String = ""
    var lastQuestion: String = ""
    var lastAnswer: String = ""
    var lastError: String = ""
}

struct AnswerItem: Identifiable {
    let id: UUID
    let createdAt: Double
    let question: String
    let answer: String

    init(createdAt: Double, question: String, answer: String) {
        self.id = UUID()
        self.createdAt = createdAt
        self.question = question
        self.answer = answer
    }
}
