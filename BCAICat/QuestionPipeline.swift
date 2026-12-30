import Foundation

/// Lightweight port of the live-comment question filter used by the Android/Linux
/// versions of BC AI Cat. Keeps the important rules for live rooms:
/// noise/platform UI filtering, question detection and cooldown de-duplication.
final class QuestionPipeline {
    struct Candidate {
        let nick: String
        let content: String
    }

    private var recent: [(key: String, at: TimeInterval)] = []

    func pickQuestion(from lines: [String], config: AppConfig) -> Candidate? {
        let now = Date().timeIntervalSince1970
        let cooldown = max(1.0, config.cooldownSeconds)
        recent.removeAll { now - $0.at > cooldown }

        var candidates: [Candidate] = []
        for raw in lines {
            let line = normalizeOCR(raw.trimmingCharacters(in: .whitespacesAndNewlines))
            guard looksLikeQuestion(line) else { continue }
            let parts = splitSpeaker(line)
            guard !parts.content.isEmpty else { continue }
            candidates.append(Candidate(nick: parts.nick, content: parts.content))
        }

        // Prefer longer, more complete questions first.
        let ordered = candidates.sorted { $0.content.count > $1.content.count }
        var seenThisFrame = Set<String>()
        for candidate in ordered {
            let k = key(candidate.content)
            if k.isEmpty || seenThisFrame.contains(k) { continue }
            seenThisFrame.insert(k)
            if candidate.nick.isEmpty && !isCredibleQuestion(content: candidate.content) { continue }
            if recent.contains(where: { $0.key == k || similarity($0.key, k) >= 0.80 }) { continue }
            recent.append((k, now))
            if recent.count > 200 { recent.removeFirst(recent.count - 200) }
            return candidate
        }
        return nil
    }

    func reset() {
        recent.removeAll()
    }

    func markAnswered(_ content: String) {
        let now = Date().timeIntervalSince1970
        recent.append((key(content), now))
        // Bound the dedup window: without a cap a busy room grows `recent`
        // without limit and the similarity scan slows every frame.
        if recent.count > 200 { recent.removeFirst(recent.count - 200) }
    }

    // MARK: - Text helpers

    private let questionMarkers: [String] = [
        "?", "？", "吗", "呢", "怎么", "为什么", "为啥", "多少", "哪里", "哪个",
        "哪", "哪家", "哪款", "谁的", "谁", "能不能", "可不可以", "可以吗",
        "有没有", "咋", "什么", "几点", "是不是", "多久", "多远", "贵不贵",
        "好不好", "要不要", "行不行", "多钱", "几块", "几张", "几个", "几号",
        "几天", "几次", "么", "嘛"
    ]
    private let weakQuantifiers: Set<String> = [
        "几个", "几张", "几块", "几天", "几次", "几号", "几片", "几盒",
        "几袋", "几瓶", "几件", "几克"
    ]
    private let requestMarkers: [String] = [
        "介绍", "推荐", "上链接", "给个链接", "要链接", "来一个", "来一款",
        "来个", "想买", "有卖", "怎么卖"
    ]
    private let skipPhrases: [String] = [
        "说点什么", "点击进入直播间", "正在直播", "欢迎来到直播间",
        "严禁未成年人", "理性消费", "谨防网络诈骗", "关注"
    ]
    private let promoPhrases: [String] = [
        "自动打卡", "人气+", "人气＋", "找我", "加V", "加v", "私信",
        "橱窗", "小号", "唯一账号", "粉丝团", "灯牌", "点亮", "打卡",
        "领福利", "截屏", "扫码", "抢福袋"
    ]
    private let systemEndings: [String] = [
        "点赞了直播间", "分享了直播间", "关注了主播", "加入了粉丝团",
        "加入了直播间", "进入直播间"
    ]
    private let strongNotice: [String] = [
        "未成年人打赏", "禁止未成年人", "理性消费", "谨防网络诈骗",
        "私下交易", "及时举报", "色情低俗", "违法违规", "不良内容",
        "参与玩法", "公开信息", "匿名处理"
    ]
    private let noticePhrases: [String] = [
        "平台倡导", "理性消费", "谨防网络诈骗", "请及时举报",
        "未成年人", "违法违规", "色情低俗", "不良内容"
    ]
    private let weakStatementPrefixes: [String] = [
        "买了", "卖了", "用了", "吃了", "喝了", "拿了", "去了", "做了", "带了", "放了"
    ]

    private let trimChars = CharacterSet(charactersIn: " 　，。！!…~～、;；,.")

    func key(_ text: String) -> String {
        let scalars = text.unicodeScalars.filter { scalar in
            !CharacterSet.whitespacesAndNewlines.contains(scalar)
                && !CharacterSet.punctuationCharacters.contains(scalar)
                && !CharacterSet.symbols.contains(scalar)
        }
        return String(String.UnicodeScalarView(scalars))
    }

    private func cjkCount(_ text: String) -> Int {
        text.unicodeScalars.filter { $0.value >= 0x4E00 && $0.value <= 0x9FFF }.count
    }

    private func hasCJK(_ text: String) -> Bool {
        cjkCount(text) > 0
    }

    private func normalizeOCR(_ text: String) -> String {
        text.replacingOccurrences(of: "美注", with: "关注")
            .replacingOccurrences(of: "芙注", with: "关注")
            .replacingOccurrences(of: "关主", with: "关注")
            .replacingOccurrences(of: "直搔间", with: "直播间")
            .replacingOccurrences(of: "直择间", with: "直播间")
    }

    private func cleanNick(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespaces)
        if s.isEmpty { return s }
        let leading = CharacterSet(charactersIn: " ◆◇▪▫•·✹✺*")
        s = s.trimmingCharacters(in: leading)
        // Strip leading "榜12" / "12" badges.
        let chars = Array(s)
        var idx = 0
        if chars.first == "榜" {
            idx = 1
            while idx < chars.count && chars[idx].isNumber { idx += 1 }
        } else {
            while idx < chars.count && chars[idx].isNumber { idx += 1 }
            if idx == chars.count || idx == 0 || !(0x4E00...0x9FFF).contains(chars[idx].unicodeScalars.first!.value) {
                idx = 0
            }
        }
        s = String(chars[idx...])
        return s.trimmingCharacters(in: CharacterSet(charactersIn: " ，。！!,.\t"))
    }

    func splitSpeaker(_ line: String) -> (nick: String, content: String) {
        let t = line.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("http://") || t.hasPrefix("https://") { return ("", t) }
        let chars = Array(t)
        var first = -1
        for (i, ch) in chars.enumerated() where ch == ":" || ch == "：" {
            first = i
            break
        }
        if first <= 0 { return ("", t) }
        let before = String(chars[0..<first]).trimmingCharacters(in: .whitespaces)
        let after = String(chars[(first + 1)...]).trimmingCharacters(in: .whitespaces)
        if before.count <= 2 && before.allSatisfy({ $0.isNumber }) && after.first?.isNumber == true && after.prefix(2).count == 2 && after.prefix(2).allSatisfy({ $0.isNumber }) {
            return ("", t)
        }
        if first <= 20 {
            return (cleanNick(before), after)
        }
        // Fallback to the last colon for long lines.
        if let r = t.range(of: "：", options: .backwards) ?? t.range(of: ":", options: .backwards) {
            if r.lowerBound != t.startIndex {
                let nick = String(t[t.startIndex..<r.lowerBound]).trimmingCharacters(in: .whitespaces)
                let content = String(t[r.upperBound...]).trimmingCharacters(in: .whitespaces)
                return (cleanNick(nick), content)
            }
        }
        return ("", t)
    }

    private func contentPart(_ line: String) -> String {
        splitSpeaker(line).content
    }

    private func questionish(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespaces)
        if t.hasSuffix("?") || t.hasSuffix("？") { return true }
        if let last = t.last, "吗呢嘛哪谁".contains(last) { return true }
        return ["怎么", "如何", "哪里", "哪个", "多少", "能不能", "可以吗"].contains { t.contains($0) }
    }

    private func isPlatformNotice(_ line: String) -> Bool {
        let t = line.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("通知") && (t.count >= 20 || noticePhrases.contains { t.contains($0) }) { return true }
        if !questionish(t) && strongNotice.contains(where: { t.contains($0) }) { return true }
        if t.count < 30 { return false }
        return noticePhrases.filter { t.contains($0) }.count >= 2
    }

    private func isPlatformUILine(_ line: String) -> Bool {
        let t = line.trimmingCharacters(in: .whitespaces)
        if isPlatformNotice(t) { return true }
        if t.contains("推荐了直播") || t.contains("推荐直播给") || t.hasPrefix("推荐理由") { return true }
        if t.contains("购物车") && t.contains("开价") { return true }
        if t.hasPrefix("欢迎来到直播间") { return true }
        if t.contains("了直播间") && t.hasSuffix("间") { return true }
        if systemEndings.contains(where: { t.hasSuffix($0) }) { return true }
        if !questionish(t) && promoPhrases.contains(where: { t.contains($0) }) { return true }
        return false
    }

    private func validQuestionMark(_ body: String) -> Bool {
        let chars = Array(body)
        var idx = -1
        for (i, ch) in chars.enumerated() where ch == "?" || ch == "？" { idx = i }
        if idx < 0 { return false }
        let before = String(chars[0..<idx]).trimmingCharacters(in: CharacterSet(charactersIn: " 　"))
        guard let lastBefore = before.last else { return false }
        if lastBefore.isNumber || ")]}）】".contains(lastBefore) { return false }
        let after = String(chars[(idx + 1)...]).trimmingCharacters(in: CharacterSet(charactersIn: " \t　"))
        if let firstAfter = after.first, firstAfter.isNumber || ")]}）】".contains(firstAfter) {
            if !"吗呢嘛么".contains(lastBefore) { return false }
        }
        if cjkCount(before) < 2 { return false }
        let tail = body.trimmingCharacters(in: trimChars)
        if tail.hasSuffix("?") || tail.hasSuffix("？") { return true }
        if questionMarkers.contains(where: { $0.count >= 2 && body.contains($0) }) { return true }
        return body.contains(where: { "吗呢嘛".contains($0) })
    }

    private func hasShaQuestion(_ body: String) -> Bool {
        let chars = Array(body)
        for (i, ch) in chars.enumerated() where ch == "啥" {
            let next = i + 1 < chars.count ? chars[i + 1] : nil
            let prev = i > 0 ? chars[i - 1] : nil
            if let next = next, !"也都不没".contains(next) { return true }
            if let prev = prev, "为什干".contains(prev) { return true }
        }
        return false
    }

    private func entrySuffix(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: CharacterSet(charactersIn: "?？ 　。!！"))
        return t.hasSuffix("来了") || t.hasSuffix("來了") || t.hasSuffix("加入") || t.hasSuffix("进入了直播间") || t.hasSuffix("进入直播间")
    }

    private func isGiftRow(_ text: String) -> Bool {
        if cjkCount(text) > 8 { return false }
        if text.contains("送出") { return true }
        let t = text.trimmingCharacters(in: .whitespaces)
        // Matches "x2", "× 3" style suffixes.
        let lower = t.lowercased()
        if let range = lower.range(of: "x", options: .backwards) {
            let suffix = lower[range.upperBound...].trimmingCharacters(in: .whitespaces)
            if !suffix.isEmpty && suffix.allSatisfy({ $0.isNumber }) { return true }
        }
        if let range = t.range(of: "×", options: .backwards) {
            let suffix = t[range.upperBound...].trimmingCharacters(in: .whitespaces)
            if !suffix.isEmpty && suffix.allSatisfy({ $0.isNumber }) { return true }
        }
        return false
    }

    func looksLikeQuestion(_ line: String) -> Bool {
        let text = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count >= 3 && text.count <= 80 else { return false }
        if isPlatformUILine(text) { return false }
        guard hasCJK(text) else { return false }
        let hasSpeaker = text.contains(":") || text.contains("：")
        if !hasSpeaker && entrySuffix(text) { return false }
        let body = contentPart(text).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return false }
        if let first = body.first, "么嘛呢".contains(first) { return false }
        if isGiftRow(text) { return false }

        let statements = ["不管", "无论", "没什么", "多少都", "多少也", "谁都", "哪都", "怎么都", "怎么也不"]
        let isStatement = statements.contains { body.contains($0) }
        var strong = false
        if !isStatement {
            if validQuestionMark(body) || hasShaQuestion(body) {
                strong = true
            } else if requestMarkers.contains(where: { body.contains($0) }) {
                strong = true
            } else {
                for marker in questionMarkers {
                    if weakQuantifiers.contains(marker) {
                        guard let r = body.range(of: marker) else { continue }
                        let idx = body.distance(from: body.startIndex, to: r.lowerBound)
                        let prefixStart = body.index(r.lowerBound, offsetBy: -min(4, idx))
                        let prefix = String(body[prefixStart..<r.lowerBound])
                        let distanceToEnd = body.distance(from: r.lowerBound, to: body.endIndex)
                        let atEnd = distanceToEnd <= 8
                        let past = weakStatementPrefixes.contains { prefix.contains($0) }
                        let intentWords = ["有", "要", "能", "可以", "想", "买", "拍", "送", "吃", "喝", "用", "戴", "穿", "需要", "多少"]
                        let intent = intentWords.contains { prefix.contains($0) }
                        let ends = body.trimmingCharacters(in: trimChars).hasSuffix(marker)
                        if !past && atEnd && (ends || intent) {
                            strong = true
                            break
                        }
                    } else if marker.count == 1 {
                        if marker == "谁" || marker == "哪" {
                            if body.contains(marker) {
                                strong = true
                                break
                            }
                        } else if body.trimmingCharacters(in: trimChars).hasSuffix(marker) {
                            strong = true
                            break
                        }
                    } else if body.contains(marker) {
                        strong = true
                        break
                    }
                }
            }
        }
        if !strong { return false }
        let k = key(text)
        if skipPhrases.contains(where: { key($0) == k }) { return false }
        if k.count <= 14 && (k.contains("说点什么") || k.contains("点击进入直播间")) { return false }
        return true
    }

    private func isCredibleQuestion(content: String) -> Bool {
        if cjkCount(content) < 7 { return false }
        let tail = content.trimmingCharacters(in: trimChars)
        if tail.hasSuffix("吗") || tail.hasSuffix("呢") || tail.hasSuffix("嘛") || tail.hasSuffix("么") || tail.hasSuffix("?") || tail.hasSuffix("？") {
            return true
        }
        return questionMarkers.contains(where: { $0.count >= 2 && content.contains($0) })
    }

    // MARK: - Similarity

    private func grams(_ s: String) -> [String] {
        let chars = Array(s)
        var out: [String] = []
        for (i, ch) in chars.enumerated() {
            out.append(String(ch))
            if i + 1 < chars.count {
                out.append(String(chars[i...i + 1]))
            }
        }
        return out
    }

    func similarity(_ a: String, _ b: String) -> Double {
        let ka = key(a)
        let kb = key(b)
        if ka.isEmpty || kb.isEmpty { return 0 }
        if ka == kb { return 1 }
        var ca: [String: Int] = [:]
        var cb: [String: Int] = [:]
        for g in grams(ka) { ca[g, default: 0] += 1 }
        for g in grams(kb) { cb[g, default: 0] += 1 }
        var inter = 0
        for (g, v) in ca {
            inter += min(v, cb[g] ?? 0)
        }
        let total = ca.values.reduce(0, +) + cb.values.reduce(0, +)
        return total > 0 ? 2.0 * Double(inter) / Double(total) : 0
    }
}
