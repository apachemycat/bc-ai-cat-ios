import Foundation

/// Keyword reply rules: checked before the answer cache and the LLM.
/// Lower `priority` wins; ties keep config order. Matching is a
/// case-insensitive substring test against any of the rule's keywords.
enum ReplyRuleEngine {
    static func match(_ question: String, rules: [ReplyRule]) -> String? {
        let haystack = question.lowercased()
        var ordered: [(index: Int, rule: ReplyRule)] = rules.enumerated()
            .filter { $0.element.enabled && !$0.element.keywords.isEmpty && !$0.element.answer.isEmpty }
            .map { (index: $0.offset, rule: $0.element) }
        ordered.sort { $0.rule.priority != $1.rule.priority ? $0.rule.priority < $1.rule.priority : $0.index < $1.index }
        for (_, rule) in ordered {
            for keyword in rule.keywords where !keyword.isEmpty {
                if haystack.contains(keyword.lowercased()) {
                    return rule.answer
                }
            }
        }
        return nil
    }
}
