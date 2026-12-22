import Foundation

/// Detects viewer join notices in OCR lines (e.g. Kuaishou "昵称 加入，来自…",
/// Douyin "昵称 来了") and returns a nickname to welcome back.
final class EntryAnnouncer {
    private var lastSeenAt: [String: TimeInterval] = [:]
    private var initialized = false
    private var lastWelcomeAt: TimeInterval = 0
    private let repeatCooldown: TimeInterval = 600
    private let minGap: TimeInterval = 4

    /// Returns one new viewer nickname to announce, or nil.
    func handle(lines: [String]) -> String? {
        let now = Date().timeIntervalSince1970
        var names: [String] = []
        for raw in lines {
            guard let name = EntryAnnouncer.extractName(from: raw) else { continue }
            if !names.contains(name) { names.append(name) }
        }

        // Seed existing join notices on the first scan so we don't welcome
        // viewers who were already in the room before the assistant started.
        if !initialized {
            initialized = true
            for name in names { lastSeenAt[name] = now }
            return nil
        }

        guard !names.isEmpty else { return nil }
        guard now - lastWelcomeAt >= minGap else { return nil }
        for name in names {
            if let seen = lastSeenAt[name], now - seen < repeatCooldown { continue }
            lastSeenAt[name] = now
            lastWelcomeAt = now
            return name
        }
        return nil
    }

    static func extractName(from line: String) -> String? {
        let t = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.count >= 2 && t.count <= 100 else { return nil }

        let skipWords = [
            "粉丝团", "关注了", "点赞", "送出了", "送礼", "连麦", "连线",
            "加入粉丝", "分享了", "收藏", "正在直播", "平台", "通知",
            "说点什么", "点击进入"
        ]
        if skipWords.contains(where: { t.contains($0) }) { return nil }

        let markers = ["加入了直播间", "加入直播间", "进入了直播间", "进入直播间", "加入", "来了"]
        var prefix: String?
        for marker in markers {
            if let range = t.range(of: marker) {
                prefix = String(t[..<range.lowerBound])
                break
            }
        }
        guard var raw = prefix else { return nil }
        raw = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return nil }
        if raw.contains("来自") || raw.contains("欢迎") { return nil }

        let tokens = raw.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }
        var kept: [String] = []
        for token in tokens {
            let cleaned = token.trimmingCharacters(in: CharacterSet(charactersIn: "◆◇▪▫•·✹✺*★☆▲△▼▽♥❤♡+"))
            if cleaned.isEmpty { continue }
            if cleaned.allSatisfy({ $0.isNumber }) { continue }
            if cleaned.count <= 3 && cleaned.allSatisfy({ "0123456789LlVv榜粉丝团".contains($0) }) { continue }
            kept.append(cleaned)
        }
        var name = kept.joined()

        // "快手用户1697682722909" -> "快手用户"
        if let range = name.range(of: "快手用户") {
            let after = name[range.upperBound...]
            if !after.isEmpty && after.allSatisfy({ $0.isNumber }) {
                name = "快手用户"
            }
        }
        name = name.trimmingCharacters(in: CharacterSet(charactersIn: " ，。！？、：:；;,.!?~～…\"'“”‘’()（）[]【】"))
        if name.isEmpty || name == "用户" { return nil }
        if name.count > 10 { name = String(name.prefix(10)) }
        return name
    }
}
