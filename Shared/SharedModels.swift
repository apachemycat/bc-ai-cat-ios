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
    /// Background music: independent toggle (not tied to listening), played
    /// through the same AVAudioSession so it is injected into the mic.
    var musicEnabled: Bool
    var musicVolume: Float
    /// Live platform label used for status reporting / future per-platform tuning.
    var platform: String
    /// gz-ai-bc-server cloud sync identity and settings (host app only).
    var deviceId: String
    var deviceName: String
    var cloudSyncEnabled: Bool
    var cloudServerURL: String
    var cloudSyncToken: String
    var cloudSyncIntervalSec: Int
    var cloudConfigHash: String
    var cloudConfigVersion: Int
    /// Answer cache: repeat questions (similarity >= threshold, seen at
    /// least twice) are answered from disk instead of calling the LLM.
    var answerCacheEnabled: Bool
    var answerCacheSimilarity: Double
    /// Keyword reply rules, checked before the cache and the LLM.
    var replyRules: [ReplyRule]
    /// Compliance guard: banned words are rewritten (confirmMode "off") or
    /// held for manual approval ("risky" / "all"). All speech is audited.
    var complianceEnabled: Bool
    var bannedWords: [String]
    var confirmMode: String
    /// Gift / fan-rank / level-up announcements from OCR lines.
    var giftAnnounceEnabled: Bool
    /// Story mode: LLM generates a whole themed story (JSON segments),
    /// played segment by segment with gaps, idle-time only by default.
    var storyModeEnabled: Bool
    var storyTheme: String
    var storyThemes: [String]
    var storyStyle: String
    var storySegments: Int
    var storySegmentSentences: Int
    var storyGapSec: Int
    var storyCooldownSec: Int
    var storyIdleOnly: Bool
    var storyIdleThresholdSec: Int
    var storyPrefetchNext: Bool
    var storyCacheMax: Int
    var storyCacheTtlDays: Int
    var storyDedupHours: Int
    var storyMaxPerHour: Int
    var storyPromptTemplate: String
    var storyAudienceAge: String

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
        cooldownSeconds = 10.0
        maxTokens = 120
        temperature = 0.4
        ttsRate = 0.52
        ocrInterval = 1.0
        ttsEnabled = true
        musicEnabled = false
        musicVolume = 0.5
        platform = "douyin"
        deviceId = ""
        deviceName = ""
        cloudSyncEnabled = true
        cloudServerURL = "http://192.168.3.247:8789"
        cloudSyncToken = ""
        cloudSyncIntervalSec = 600
        cloudConfigHash = ""
        cloudConfigVersion = 0
        answerCacheEnabled = true
        answerCacheSimilarity = 0.80
        replyRules = AppConfig.defaultReplyRules
        complianceEnabled = true
        bannedWords = AppConfig.defaultBannedWords
        confirmMode = "off"
        giftAnnounceEnabled = true
        storyModeEnabled = false
        storyTheme = ""
        storyThemes = []
        storyStyle = "bedtime"
        storySegments = 8
        storySegmentSentences = 3
        storyGapSec = 40
        storyCooldownSec = 20
        storyIdleOnly = true
        storyIdleThresholdSec = 20
        storyPrefetchNext = true
        storyCacheMax = 20
        storyCacheTtlDays = 7
        storyDedupHours = 24
        storyMaxPerHour = 0
        storyPromptTemplate = ""
        storyAudienceAge = "all"
    }

    static let defaultBannedWords: [String] = [
        "加微信", "加v", "私信我", "扫码", "包治百病", "根治",
        "稳赚", "零风险", "百分百", "绝对保证", "免费领取"
    ]

    /// Banned words considered high-risk: with confirmMode "risky" only
    /// these are held for manual approval, the rest are rewritten away.
    static let riskyBannedWords: Set<String> = [
        "包治百病", "根治", "稳赚", "零风险", "百分百", "绝对保证"
    ]

    static let defaultReplyRules: [ReplyRule] = [
        ReplyRule(keywords: ["上链接", "链接", "给个链接"], answer: "链接正在准备中，稍等一下哈", priority: 10),
        ReplyRule(keywords: ["多少钱", "价格", "几块钱", "多钱"], answer: "价格以页面显示为准，详情主播会说明", priority: 20),
        ReplyRule(keywords: ["哪里发货", "发货", "几天到"], answer: "发货信息以页面为准，谢谢支持", priority: 30)
    ]

    enum CodingKeys: String, CodingKey {
        case llmBaseURL, llmModel, llmAPIKey, systemPrompt
        case cropTop, cropBottom, cropLeft, cropRight
        case cooldownSeconds, maxTokens, temperature, ttsRate, ocrInterval, ttsEnabled
        case musicEnabled, musicVolume
        case platform
        case deviceId, deviceName, cloudSyncEnabled, cloudServerURL, cloudSyncToken
        case cloudSyncIntervalSec, cloudConfigHash, cloudConfigVersion
        case answerCacheEnabled, answerCacheSimilarity, replyRules
        case complianceEnabled, bannedWords, confirmMode, giftAnnounceEnabled
        case storyModeEnabled, storyTheme, storyThemes, storyStyle, storySegments
        case storySegmentSentences, storyGapSec, storyCooldownSec, storyIdleOnly
        case storyIdleThresholdSec, storyPrefetchNext, storyCacheMax, storyCacheTtlDays
        case storyDedupHours, storyMaxPerHour, storyPromptTemplate, storyAudienceAge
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
        musicEnabled = try c.decodeIfPresent(Bool.self, forKey: .musicEnabled) ?? d.musicEnabled
        musicVolume = try c.decodeIfPresent(Float.self, forKey: .musicVolume) ?? d.musicVolume
        platform = try c.decodeIfPresent(String.self, forKey: .platform) ?? d.platform
        deviceId = try c.decodeIfPresent(String.self, forKey: .deviceId) ?? d.deviceId
        deviceName = try c.decodeIfPresent(String.self, forKey: .deviceName) ?? d.deviceName
        cloudSyncEnabled = try c.decodeIfPresent(Bool.self, forKey: .cloudSyncEnabled) ?? d.cloudSyncEnabled
        cloudServerURL = try c.decodeIfPresent(String.self, forKey: .cloudServerURL) ?? d.cloudServerURL
        cloudSyncToken = try c.decodeIfPresent(String.self, forKey: .cloudSyncToken) ?? d.cloudSyncToken
        cloudSyncIntervalSec = try c.decodeIfPresent(Int.self, forKey: .cloudSyncIntervalSec) ?? d.cloudSyncIntervalSec
        cloudConfigHash = try c.decodeIfPresent(String.self, forKey: .cloudConfigHash) ?? d.cloudConfigHash
        cloudConfigVersion = try c.decodeIfPresent(Int.self, forKey: .cloudConfigVersion) ?? d.cloudConfigVersion
        answerCacheEnabled = try c.decodeIfPresent(Bool.self, forKey: .answerCacheEnabled) ?? d.answerCacheEnabled
        answerCacheSimilarity = try c.decodeIfPresent(Double.self, forKey: .answerCacheSimilarity) ?? d.answerCacheSimilarity
        replyRules = try c.decodeIfPresent([ReplyRule].self, forKey: .replyRules) ?? d.replyRules
        complianceEnabled = try c.decodeIfPresent(Bool.self, forKey: .complianceEnabled) ?? d.complianceEnabled
        bannedWords = try c.decodeIfPresent([String].self, forKey: .bannedWords) ?? d.bannedWords
        confirmMode = try c.decodeIfPresent(String.self, forKey: .confirmMode) ?? d.confirmMode
        giftAnnounceEnabled = try c.decodeIfPresent(Bool.self, forKey: .giftAnnounceEnabled) ?? d.giftAnnounceEnabled
        storyModeEnabled = try c.decodeIfPresent(Bool.self, forKey: .storyModeEnabled) ?? d.storyModeEnabled
        storyTheme = try c.decodeIfPresent(String.self, forKey: .storyTheme) ?? d.storyTheme
        storyThemes = try c.decodeIfPresent([String].self, forKey: .storyThemes) ?? d.storyThemes
        storyStyle = try c.decodeIfPresent(String.self, forKey: .storyStyle) ?? d.storyStyle
        storySegments = try c.decodeIfPresent(Int.self, forKey: .storySegments) ?? d.storySegments
        storySegmentSentences = try c.decodeIfPresent(Int.self, forKey: .storySegmentSentences) ?? d.storySegmentSentences
        storyGapSec = try c.decodeIfPresent(Int.self, forKey: .storyGapSec) ?? d.storyGapSec
        storyCooldownSec = try c.decodeIfPresent(Int.self, forKey: .storyCooldownSec) ?? d.storyCooldownSec
        storyIdleOnly = try c.decodeIfPresent(Bool.self, forKey: .storyIdleOnly) ?? d.storyIdleOnly
        storyIdleThresholdSec = try c.decodeIfPresent(Int.self, forKey: .storyIdleThresholdSec) ?? d.storyIdleThresholdSec
        storyPrefetchNext = try c.decodeIfPresent(Bool.self, forKey: .storyPrefetchNext) ?? d.storyPrefetchNext
        storyCacheMax = try c.decodeIfPresent(Int.self, forKey: .storyCacheMax) ?? d.storyCacheMax
        storyCacheTtlDays = try c.decodeIfPresent(Int.self, forKey: .storyCacheTtlDays) ?? d.storyCacheTtlDays
        storyDedupHours = try c.decodeIfPresent(Int.self, forKey: .storyDedupHours) ?? d.storyDedupHours
        storyMaxPerHour = try c.decodeIfPresent(Int.self, forKey: .storyMaxPerHour) ?? d.storyMaxPerHour
        storyPromptTemplate = try c.decodeIfPresent(String.self, forKey: .storyPromptTemplate) ?? d.storyPromptTemplate
        storyAudienceAge = try c.decodeIfPresent(String.self, forKey: .storyAudienceAge) ?? d.storyAudienceAge
    }
}

/// Keyword reply rule: when any keyword appears in the question, `answer`
/// is spoken instead of calling the LLM. Lower `priority` wins.
struct ReplyRule: Codable, Equatable, Identifiable {
    var id: UUID
    var keywords: [String]
    var answer: String
    var enabled: Bool
    var priority: Int

    init(id: UUID = UUID(), keywords: [String], answer: String, enabled: Bool = true, priority: Int = 100) {
        self.id = id
        self.keywords = keywords
        self.answer = answer
        self.enabled = enabled
        self.priority = priority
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
