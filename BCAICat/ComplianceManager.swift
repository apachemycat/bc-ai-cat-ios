import Foundation

/// Compliance guard for spoken answers. Banned words in the configured
/// list are either rewritten out of the text (confirmMode "off"), or
/// held for manual approval ("risky": only high-risk words such as
/// medical/finance claims; "all": any banned word). Every decision is
/// appended to Documents/audit.jsonl (capped at 200 lines).
final class ComplianceManager {
    enum Action: Equatable {
        case pass
        case rewrite(String)
        case pending
    }

    struct PendingConfirmation: Identifiable, Equatable {
        let id: UUID
        let question: String
        let answer: String
        let createdAt: TimeInterval
        let kind: String

        init(question: String, answer: String, kind: String = "answer") {
            self.id = UUID()
            self.question = question
            self.answer = answer
            self.createdAt = Date().timeIntervalSince1970
            self.kind = kind
        }
    }

    private let lock = NSLock()
    private let auditURL: URL

    init() {
        auditURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("audit.jsonl")
    }

    func check(text: String, config: AppConfig) -> Action {
        guard config.complianceEnabled, !config.bannedWords.isEmpty else {
            audit(kind: "answer", action: "pass", text: text)
            return .pass
        }
        let hits = config.bannedWords.filter { !$0.isEmpty && text.contains($0) }
        guard !hits.isEmpty else {
            audit(kind: "answer", action: "pass", text: text)
            return .pass
        }
        switch config.confirmMode {
        case "all":
            audit(kind: "answer", action: "pending", text: text, hits: hits)
            return .pending
        case "risky":
            if hits.contains(where: { AppConfig.riskyBannedWords.contains($0) }) {
                audit(kind: "answer", action: "pending", text: text, hits: hits)
                return .pending
            }
            let rewritten = Self.rewrite(text, banned: hits)
            audit(kind: "answer", action: "rewrite", text: text, hits: hits)
            return .rewrite(rewritten)
        default: // "off"
            let rewritten = Self.rewrite(text, banned: hits)
            audit(kind: "answer", action: "rewrite", text: text, hits: hits)
            return .rewrite(rewritten)
        }
    }

    func audit(kind: String, action: String, text: String, hits: [String] = []) {
        lock.lock()
        defer { lock.unlock() }
        var entry: [String: Any] = [
            "ts": Date().timeIntervalSince1970,
            "kind": kind,
            "action": action,
            "text": String(text.prefix(200))
        ]
        if !hits.isEmpty { entry["hits"] = hits }
        guard let data = try? JSONSerialization.data(withJSONObject: entry) else { return }
        var line = data
        line.append(0x0A)
        if let existing = try? Data(contentsOf: auditURL) {
            var combined = existing + line
            // Cap at the last 200 lines.
            let lines = combined.split(separator: 0x0A, omittingEmptySubsequences: true)
            if lines.count > 200 {
                var kept = Data()
                for line in lines.suffix(200) {
                    kept.append(line)
                    kept.append(0x0A)
                }
                combined = kept
            }
            try? combined.write(to: auditURL, options: .atomic)
        } else {
            try? line.write(to: auditURL, options: .atomic)
        }
    }

    static func rewrite(_ text: String, banned: [String]) -> String {
        var out = text
        for word in banned where !word.isEmpty {
            out = out.replacingOccurrences(of: word, with: "")
        }
        // Collapse gaps left by removals.
        while out.contains("  ") { out = out.replacingOccurrences(of: "  ", with: " ") }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
