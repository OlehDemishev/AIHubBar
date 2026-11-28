import Foundation

/// «Похожие скиллы» in «Порядок»: the person's model reads the names and descriptions of the skills switched on for
/// Claude Code and groups the ones that cover the same tasks — the agent may load the wrong one, or two for one task.
/// Only on a click; the model sees nothing but those lines, and a group is made of numbers from the list it was given.
extension SkillAsk {
    static let maxOverlapSkills = 80
    static let maxOverlapGroups = 8
    static let maxOverlapGroupSize = 6
    /// A reason or an advice line: two sentences fit, a paragraph doesn't.
    static let maxOverlapLine = 320

    struct OverlapGroup: Identifiable, Equatable, Sendable {
        var skills: [SkillCatalog.ContextCost]
        /// The model's lines, in the interface language. Untrusted text.
        var why: String
        var advice: String
        var id: String { skills.map { String($0.skillID) }.joined(separator: ",") }
    }

    /// What the groups were found for: the set of skills with their contents.
    static func overlapKey(_ skills: [SkillCatalog.ContextCost]) -> String {
        hash(skills.map { "\($0.name)\n\($0.copies.first?.contentHash ?? "")" }.sorted().joined(separator: "\n"))
    }

    static func overlapPrompt(skills: [(name: String, description: String)], nonce: String, language: String) -> SkillReviewer.Prompt {
        let system = """
            You look at the Agent Skills switched on for one AI coding agent: each is a name and the description the agent reads \
            to decide when to load it. Find groups of skills that cover the same tasks, so that the agent could load the wrong one \
            or two of them for one task. Only real overlaps: the same kind of task, not merely the same broad field \
            (an animation builder and an animation reviewer overlap; a PDF skill and a Word skill do not).
            For each group give "why": one sentence in \(language) on what they both claim; and "advice": one or two short sentences in \(language) \
            on which one to keep switched on, or how their descriptions could tell them apart. \
            At most \(maxOverlapGroups) groups, 2 to \(maxOverlapGroupSize) skills each, each skill in one group at most, by the numbers given. \
            If no skills overlap, answer with an empty list. Safety is not yours to judge.

            \(dataRules(nonce))
            The skills are between the SKILLS markers, one per line: its number, its name, its description.

            Answer with exactly one JSON object and nothing else: {"groups": [{"skills": [integer], "why": string, "advice": string}]}
            """
        let lines = skills.enumerated().map { index, skill in
            "\(index + 1). \(dataLine(skill.name, limit: 64)) — \(dataLine(skill.description, limit: textChars))"
        }.joined(separator: "\n")
        return SkillReviewer.Prompt(system: system, user: block(nonce, "SKILLS", lines),
                                    schema: (try? JSONSerialization.data(withJSONObject: [
                                        "type": "object", "additionalProperties": false, "required": ["groups"],
                                        "properties": ["groups": ["type": "array", "items": [
                                            "type": "object", "additionalProperties": false, "required": ["skills", "why", "advice"],
                                            "properties": ["skills": ["type": "array", "items": ["type": "integer"]],
                                                           "why": ["type": "string"], "advice": ["type": "string"]]]]],
                                    ] as [String: Any])) ?? Data(),
                                    effort: "low", maxTokens: 4000, fallbacks: false)
    }

    /// The groups of an answer, by the numbers of `skills`: unknown and repeated numbers dropped, a skill in one group
    /// only, groups of fewer than two left out. nil when unreadable; an empty list is a real answer.
    static func overlaps(from answer: String, skills: [SkillCatalog.ContextCost]) -> [OverlapGroup]? {
        guard let text = SkillReview.object(in: answer), let root = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any],
              let raw = root["groups"] as? [Any] else { return nil }
        guard !skills.isEmpty else { return [] }
        var used = Set<Int>()
        var groups: [OverlapGroup] = []
        for case let entry as [String: Any] in raw.prefix(maxOverlapGroups) {
            var numbers: [Int] = []
            for case let number as Int in (entry["skills"] as? [Any]) ?? []
            where (1...skills.count).contains(number) && !used.contains(number) && !numbers.contains(number) && numbers.count < maxOverlapGroupSize {
                numbers.append(number)
            }
            guard numbers.count >= 2, let why = (entry["why"] as? String).flatMap({ clean($0, limit: maxOverlapLine) }) else { continue }
            used.formUnion(numbers)
            let members = numbers.map { skills[$0 - 1] }
            groups.append(OverlapGroup(skills: members, why: why, advice: (entry["advice"] as? String).flatMap { clean($0, limit: maxOverlapLine) } ?? ""))
        }
        return groups
    }
}
