import Foundation

enum SharedConfig {
    static let appGroupID = "group.com.bcaicat.assistant"
    static let appBundleID = "com.bcaicat.assistant"
    static let extensionBundleID = "com.bcaicat.assistant.broadcast"
}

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

struct PipelineStatus: Codable {
    var extensionRunning: Bool = false
    var updatedAt: Double = 0
    var lastOCR: String = ""
    var lastQuestion: String = ""
    var lastAnswer: String = ""
    var lastError: String = ""

    init() {}

    enum CodingKeys: String, CodingKey {
        case extensionRunning, updatedAt, lastOCR, lastQuestion, lastAnswer, lastError
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        extensionRunning = try c.decodeIfPresent(Bool.self, forKey: .extensionRunning) ?? false
        updatedAt = try c.decodeIfPresent(Double.self, forKey: .updatedAt) ?? 0
        lastOCR = try c.decodeIfPresent(String.self, forKey: .lastOCR) ?? ""
        lastQuestion = try c.decodeIfPresent(String.self, forKey: .lastQuestion) ?? ""
        lastAnswer = try c.decodeIfPresent(String.self, forKey: .lastAnswer) ?? ""
        lastError = try c.decodeIfPresent(String.self, forKey: .lastError) ?? ""
    }
}

struct AnswerItem: Codable, Identifiable {
    let id: String
    let createdAt: Double
    let question: String
    let answer: String
}

enum SharedPaths {
    /// App Group container used by both the host app and the broadcast extension.
    /// Falls back to a temp folder if entitlements are missing (e.g. simulator without signing).
    static var containerURL: URL {
        if let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: SharedConfig.appGroupID) {
            return url
        }
        let fallback = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("bcaicat-shared", isDirectory: true)
        try? FileManager.default.createDirectory(at: fallback, withIntermediateDirectories: true)
        return fallback
    }

    static var configURL: URL { containerURL.appendingPathComponent("config.json") }
    static var statusURL: URL { containerURL.appendingPathComponent("status.json") }

    static var outboxURL: URL {
        let dir = containerURL.appendingPathComponent("outbox", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}

enum ConfigStore {
    private static let lock = NSLock()

    static func load() -> AppConfig {
        guard let data = try? Data(contentsOf: SharedPaths.configURL),
              let config = try? JSONDecoder().decode(AppConfig.self, from: data) else {
            return AppConfig()
        }
        return config
    }

    static func save(_ config: AppConfig) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(config) else { return }
        try? data.write(to: SharedPaths.configURL, options: .atomic)
    }

    private static func loadStatusUnlocked() -> PipelineStatus {
        guard let data = try? Data(contentsOf: SharedPaths.statusURL),
              let status = try? JSONDecoder().decode(PipelineStatus.self, from: data) else {
            return PipelineStatus()
        }
        return status
    }

    private static func saveStatusUnlocked(_ status: PipelineStatus) {
        guard let data = try? JSONEncoder().encode(status) else { return }
        try? data.write(to: SharedPaths.statusURL, options: .atomic)
    }

    static func loadStatus() -> PipelineStatus {
        lock.lock()
        defer { lock.unlock() }
        return loadStatusUnlocked()
    }

    static func saveStatus(_ status: PipelineStatus) {
        lock.lock()
        defer { lock.unlock() }
        saveStatusUnlocked(status)
    }

    static func updateStatus(_ mutate: (inout PipelineStatus) -> Void) {
        lock.lock()
        defer { lock.unlock() }
        var status = loadStatusUnlocked()
        mutate(&status)
        saveStatusUnlocked(status)
    }
}

enum Outbox {
    static func enqueue(question: String, answer: String) {
        let dir = SharedPaths.outboxURL
        let id = UUID().uuidString
        let item = AnswerItem(id: id, createdAt: Date().timeIntervalSince1970, question: question, answer: answer)
        guard let data = try? JSONEncoder().encode(item) else { return }
        let tmp = dir.appendingPathComponent(id + ".tmp")
        let dst = dir.appendingPathComponent(id + ".json")
        do {
            try data.write(to: tmp, options: .atomic)
            try? FileManager.default.removeItem(at: dst)
            try FileManager.default.moveItem(at: tmp, to: dst)
        } catch {
            return
        }
        prune(dir: dir)
    }

    static func pending() -> [AnswerItem] {
        let dir = SharedPaths.outboxURL
        let urls = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        let decoder = JSONDecoder()
        var items: [AnswerItem] = []
        for url in urls where url.pathExtension == "json" {
            if let data = try? Data(contentsOf: url), let item = try? decoder.decode(AnswerItem.self, from: data) {
                items.append(item)
            } else {
                try? FileManager.default.removeItem(at: url)
            }
        }
        return items.sorted { $0.createdAt < $1.createdAt }
    }

    static func remove(id: String) {
        let url = SharedPaths.outboxURL.appendingPathComponent(id + ".json")
        try? FileManager.default.removeItem(at: url)
    }

    private static func prune(dir: URL) {
        let urls = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        let jsonFiles = urls.filter { $0.pathExtension == "json" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        let now = Date().timeIntervalSince1970
        for (index, url) in jsonFiles.enumerated() {
            let tooMany = jsonFiles.count - index > 30
            let isOld = ((try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)?.timeIntervalSince1970 ?? now) < now - 600
            if tooMany || isOld {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }
}
