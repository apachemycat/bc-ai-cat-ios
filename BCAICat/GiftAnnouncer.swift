import Foundation

/// Detects gift / fan-rank / level-up notices in OCR lines, e.g.
/// "小明 送出 小心心", "小明 送出了棒棒糖 x3", "小明 上了粉丝榜",
/// "小明 升级了", and returns a speakable announcement.
///
/// Mirrors EntryAnnouncer's seeding (first scan only records what is
/// already on screen) and adds a per-user+gift cooldown plus a global
/// minimum gap so bursts of gifts do not flood the microphone.
final class GiftAnnouncer {
    private var lastSeen: [String: TimeInterval] = [:]
    private var initialized = false
    private var lastAnnounceAt: TimeInterval = 0
    private let repeatCooldown: TimeInterval = 60
    private let minGap: TimeInterval = 4

    func handle(lines: [String]) -> String? {
        let now = Date().timeIntervalSince1970
        var events: [(key: String, text: String)] = []
        for raw in lines {
            if let event = GiftAnnouncer.parse(raw) {
                if !events.contains(where: { $0.key == event.key }) {
                    events.append(event)
                }
            }
        }
        if !initialized {
            initialized = true
            for event in events { lastSeen[event.key] = now }
            return nil
        }
        guard !events.isEmpty, now - lastAnnounceAt >= minGap else { return nil }
        for event in events {
            if let seen = lastSeen[event.key], now - seen < repeatCooldown { continue }
            lastSeen[event.key] = now
            lastAnnounceAt = now
            return event.text
        }
        return nil
    }

    static func parse(_ line: String) -> (key: String, text: String)? {
        let t = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.count >= 3 && t.count <= 100 else { return nil }

        // Gift: "<user> 送出/送了/送/赠送 [礼物] <gift> [xN]"
        if let range = t.range(of: #"(送出了|送出|送了|赠送|送)\s*(?:礼物)?\s*"#, options: .regularExpression) {
            let user = cleanUser(String(t[..<range.lowerBound]))
            guard !user.isEmpty else { return nil }
            var gift = String(t[range.upperBound...]).trimmingCharacters(in: .whitespaces)
            var count = 1
            if let combo = gift.range(of: #"(?i)[x×]\s*(\d+)\s*$"#, options: .regularExpression) {
                let digits = String(gift[combo.lowerBound..<combo.upperBound])
                    .replacingOccurrences(of: CharacterSet(charactersIn: "xX×"), with: "")
                    .trimmingCharacters(in: .whitespaces)
                count = Int(digits) ?? 1
                gift = String(gift[..<combo.lowerBound]).trimmingCharacters(in: .whitespaces)
            }
            gift = gift.replacingOccurrences(of: #"(?:^|\s)(?:1个|一个|1|×?1)\s*"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: CharacterSet(charactersIn: " ，。！？、：:；;,.!?~～…\"'“”‘’()（）[]【】"))
            guard !gift.isEmpty else { return nil }
            let text = count > 1 ? "感谢\(user)连送\(count)个\(gift)" : "感谢\(user)送出的\(gift)"
            return ("\(user)|\(gift)", text)
        }

        // Fan rank.
        if let range = t.range(of: #"(上了粉丝榜|上了粉丝团|成为粉丝团团长|成为团长)"#, options: .regularExpression) {
            let user = cleanUser(String(t[..<range.lowerBound]))
            guard !user.isEmpty else { return nil }
            return ("\(user)|rank", "恭喜\(user)上粉丝榜，感谢支持")
        }

        // Level up.
        if let range = t.range(of: #"(升级了|升了等级|成为\d+级粉丝)"#, options: .regularExpression) {
            let user = cleanUser(String(t[..<range.lowerBound]))
            guard !user.isEmpty else { return nil }
            return ("\(user)|level", "恭喜\(user)升级啦")
        }
        return nil
    }

    static func cleanUser(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        s = s.trimmingCharacters(in: CharacterSet(charactersIn: "◆◇▪▫•·✹✺*★☆▲△▼▽♥❤♡+"))
        let tokens = s.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }
        let kept = tokens.filter { token in
            !token.allSatisfy({ $0.isNumber }) && token.count > 1
        }
        var name = kept.joined()
        if let range = name.range(of: "快手用户") {
            let after = name[range.upperBound...]
            if !after.isEmpty && after.allSatisfy({ $0.isNumber }) { name = "快手用户" }
        }
        name = name.trimmingCharacters(in: CharacterSet(charactersIn: " ，。！？、：:；;,.!?~～…\"'“”‘’()（）[]【】"))
        if name.isEmpty || name == "用户" { return "" }
        if name.count > 10 { name = String(name.prefix(10)) }
        return name
    }
}
