import Foundation

public extension String {
    /// The line being typed at the end of a draft, where `/` starts a skill's name.
    var slashLine: Substring {
        let start = lastIndex(where: \.isNewline).map { index(after: $0) }
        return self[(start ?? startIndex)...]
    }
}

public extension ChatSession {
    /// The skills a draft ending in `/name` could mean, leaving out those already attached.
    func slashMatches(in text: String, catalog: SkillCatalog) -> [AgentSkill] {
        let line = text.slashLine
        guard line.first == "/" else { return [] }
        let query = line.dropFirst()
        guard !query.contains("/"), !query.contains(where: \.isWhitespace) else { return [] }
        return AgentSkill.matching(String(query), in: attachableSkills(catalog))
    }

    /// The skills this chat's agent can use that aren't attached yet.
    func attachableSkills(_ catalog: SkillCatalog) -> [AgentSkill] {
        let pinned = Set(pinnedSkills.map { $0.lowercased() })
        return catalog.skills(for: provider).filter { !pinned.contains($0.key) }
    }
}
