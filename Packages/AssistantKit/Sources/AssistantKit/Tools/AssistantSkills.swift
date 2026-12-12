//
//  AssistantSkills.swift
//  AssistantKit
//
//  Generic SKILL.md parser, GitHub/URL/Markdown importer, progressive prompt
//  disclosure, and built-in `load_skill` / `request_agent_mode` tools.
//

import Foundation
import Observation

// MARK: - Skill Model

public nonisolated struct AssistantSkill: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public var name: String
    public var description: String
    public var version: String
    public var category: String
    public var instructions: String
    public var quickPrompt: String?
    public var isEnabled: Bool
    public var isBuiltIn: Bool
    public var sourceURL: String?
    public var updatedAt: Date

    public init(
        id: String,
        name: String,
        description: String,
        version: String = "1.0.0",
        category: String = "general",
        instructions: String,
        quickPrompt: String? = nil,
        isEnabled: Bool = true,
        isBuiltIn: Bool = false,
        sourceURL: String? = nil,
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.description = description
        self.version = version
        self.category = category
        self.instructions = instructions
        self.quickPrompt = quickPrompt
        self.isEnabled = isEnabled
        self.isBuiltIn = isBuiltIn
        self.sourceURL = sourceURL
        self.updatedAt = updatedAt
    }

    public var effectiveRunPrompt: String {
        if let quickPrompt, !quickPrompt.isEmpty { return quickPrompt }
        return String(localized: "Use the \"\(name)\" skill to assist with my request.", bundle: .module)
    }

    public var xmlSummaryElement: String {
        let desc = description.count > 200 ? String(description.prefix(200)) + "…" : description
        return """
          <skill>
            <id>\(id.xmlEscaped)</id>
            <name>\(name.xmlEscaped)</name>
            <category>\(category.xmlEscaped)</category>
            <description>\(desc.xmlEscaped)</description>
          </skill>
        """
    }
}

private extension String {
    var xmlEscaped: String {
        guard utf8.contains(where: { $0 == 0x26 || $0 == 0x3C || $0 == 0x3E }) else { return self }
        return replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    var xmlAttributeEscaped: String {
        guard utf8.contains(where: { $0 == 0x26 || $0 == 0x3C || $0 == 0x3E || $0 == 0x22 }) else { return self }
        return replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}

// MARK: - SKILL.md Parser

public nonisolated enum SkillMDParser {
    private static let nonSlugCharacters = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-")).inverted

    public struct Parsed: Sendable {
        public var name: String = "Untitled Skill"
        public var description: String = ""
        public var version: String = "1.0.0"
        public var category: String = "general"
        public var body: String = ""
    }

    public static func parse(_ raw: String, defaultCategory: String = "general") -> Parsed {
        var result = Parsed()
        result.category = defaultCategory
        var content = raw.utf8.contains(0x0D)
            ? raw.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            : raw
        if content.first == "\u{FEFF}" { content.removeFirst() }

        guard let firstNL = content.firstIndex(of: "\n"), content[..<firstNL].trimmingCharacters(in: .whitespaces) == "---" else {
            result.body = content.trimmingCharacters(in: .whitespacesAndNewlines)
            return result
        }

        var cursor = content.index(after: firstNL)
        var foundEnd: String.Index?
        var frontmatterEnd: String.Index?
        while cursor <= content.endIndex {
            let lineEnd = content[cursor...].firstIndex(of: "\n") ?? content.endIndex
            let line = content[cursor ..< lineEnd]
            if line.trimmingCharacters(in: .whitespaces) == "---" {
                foundEnd = lineEnd
                frontmatterEnd = cursor
                break
            }
            if lineEnd == content.endIndex { break }
            cursor = content.index(after: lineEnd)
        }

        guard let closingLineEnd = foundEnd, let fmEnd = frontmatterEnd else {
            result.body = content.trimmingCharacters(in: .whitespacesAndNewlines)
            return result
        }

        var fmCursor = content.index(after: firstNL)
        while fmCursor < fmEnd {
            let lineEnd = content[fmCursor ..< fmEnd].firstIndex(of: "\n") ?? fmEnd
            let line = content[fmCursor ..< lineEnd]
            if let colon = line.firstIndex(of: ":") {
                let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                var value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                if (value.hasPrefix("\"") && value.hasSuffix("\"")) || (value.hasPrefix("'") && value.hasSuffix("'")), value.count >= 2 {
                    value.removeFirst()
                    value.removeLast()
                }
                if !value.isEmpty {
                    switch key {
                    case "name": result.name = value
                    case "description": result.description = value
                    case "version": result.version = value
                    case "category": result.category = value.lowercased()
                    default: break
                    }
                }
            }
            fmCursor = lineEnd < fmEnd ? content.index(after: lineEnd) : fmEnd
        }

        if closingLineEnd < content.endIndex {
            let bodyStart = content.index(after: closingLineEnd)
            result.body = content[bodyStart...].trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return result
    }

    public static func slugify(_ name: String) -> String {
        let slug = name.lowercased()
            .components(separatedBy: nonSlugCharacters)
            .filter { !$0.isEmpty }
            .joined(separator: "-")
        return slug.isEmpty ? "skill-\(UUID().uuidString.prefix(8).lowercased())" : slug
    }

    public static func resolveRawURL(_ input: String) -> URL? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = (trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://")) ? trimmed : "https://\(trimmed)"
        guard let url = URL(string: normalized), let host = url.host?.lowercased() else { return nil }
        if host == "github.com" {
            let parts = url.pathComponents.filter { $0 != "/" }
            guard parts.count >= 4, parts[2] == "blob" || parts[2] == "tree" else { return nil }
            var path = parts.dropFirst(4).joined(separator: "/")
            if !path.lowercased().hasSuffix(".md") {
                path = path.isEmpty ? "SKILL.md" : "\(path)/SKILL.md"
            }
            return URL(string: "https://raw.githubusercontent.com/\(parts[0])/\(parts[1])/\(parts[3])/\(path)")
        }
        return url
    }
}

// MARK: - Skill Store

@MainActor
@Observable
public final class AssistantSkillStore {
    public private(set) var skills: [AssistantSkill] = []
    public let categories: [AssistantSkillCategoryDescriptor]
    public let builtInSkills: [AssistantSkill]

    private let storageKey: String
    private let defaultCategoryID: String
    private let defaults: UserDefaults
    private let session: URLSession

    public init(
        storageNamespace: String = AssistantConfiguration.default.storageNamespace,
        builtInSkills: [AssistantSkill] = [],
        categories: [AssistantSkillCategoryDescriptor] = [.general],
        defaults: UserDefaults = .standard,
        session: URLSession = .shared
    ) {
        storageKey = "\(storageNamespace).skills.v1"
        self.builtInSkills = builtInSkills
        self.categories = categories.isEmpty ? [.general] : categories
        defaultCategoryID = self.categories[0].id
        self.defaults = defaults
        self.session = session
        loadOrSeed()
    }

    public var enabledSkills: [AssistantSkill] {
        skills.filter(\.isEnabled)
    }

    public func categoryDescriptor(for id: String) -> AssistantSkillCategoryDescriptor {
        categories.first(where: { $0.id == id })
            ?? AssistantSkillCategoryDescriptor(
                id: id,
                displayName: ToolArgumentLabel.words(of: id),
                systemImage: "wand.and.stars"
            )
    }

    public func skill(idOrName query: String) -> AssistantSkill? {
        let normalized = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let exact = skills.first(where: { $0.id.lowercased() == normalized || $0.name.lowercased() == normalized }) {
            return exact
        }
        return skills.first { $0.id.lowercased().contains(normalized) || $0.name.lowercased().contains(normalized) }
    }

    public func addSkill(_ skill: AssistantSkill) {
        var candidate = skill
        if skills.contains(where: { $0.id == candidate.id }) {
            candidate = AssistantSkill(
                id: "\(candidate.id)-\(UUID().uuidString.prefix(4).lowercased())",
                name: candidate.name,
                description: candidate.description,
                version: candidate.version,
                category: candidate.category,
                instructions: candidate.instructions,
                quickPrompt: candidate.quickPrompt,
                isEnabled: candidate.isEnabled,
                isBuiltIn: false,
                sourceURL: candidate.sourceURL
            )
        }
        skills.insert(candidate, at: 0)
        persist()
    }

    public func updateSkill(_ skill: AssistantSkill) {
        guard let idx = skills.firstIndex(where: { $0.id == skill.id }) else { return }
        var updated = skill
        updated.updatedAt = Date()
        skills[idx] = updated
        persist()
    }

    public func toggleEnabled(id: String) {
        guard let idx = skills.firstIndex(where: { $0.id == id }) else { return }
        skills[idx].isEnabled.toggle()
        skills[idx].updatedAt = Date()
        persist()
    }

    public func deleteSkill(id: String) {
        skills.removeAll { $0.id == id && !$0.isBuiltIn }
        persist()
    }

    public func resetBuiltInSkill(id: String) {
        guard let template = builtInSkills.first(where: { $0.id == id }),
              let idx = skills.firstIndex(where: { $0.id == id })
        else { return }
        skills[idx] = template
        persist()
    }

    public func importFromBackup(
        customSkills: [AssistantSkill],
        disabledBuiltInIDs: Set<String>,
        replaceExisting: Bool
    ) {
        if replaceExisting {
            skills.removeAll { !$0.isBuiltIn }
        }
        for item in customSkills where !item.isBuiltIn {
            if let idx = skills.firstIndex(where: { $0.id == item.id && !$0.isBuiltIn }) {
                skills[idx] = item
            } else {
                skills.insert(item, at: 0)
            }
        }
        for idx in skills.indices where skills[idx].isBuiltIn {
            if replaceExisting {
                skills[idx].isEnabled = !disabledBuiltInIDs.contains(skills[idx].id)
            } else if disabledBuiltInIDs.contains(skills[idx].id) {
                skills[idx].isEnabled = false
            }
        }
        persist()
    }

    @discardableResult
    public func importFromMarkdown(_ raw: String, sourceURL: String? = nil) -> AssistantSkill {
        let parsed = SkillMDParser.parse(raw, defaultCategory: defaultCategoryID)
        let resolvedCategory = categories.contains(where: { $0.id == parsed.category }) ? parsed.category : defaultCategoryID
        let skill = AssistantSkill(
            id: SkillMDParser.slugify(parsed.name),
            name: parsed.name,
            description: parsed.description.isEmpty ? String(localized: "Custom assistant skill", bundle: .module) : parsed.description,
            version: parsed.version,
            category: resolvedCategory,
            instructions: parsed.body.isEmpty ? raw.trimmingCharacters(in: .whitespacesAndNewlines) : parsed.body,
            isEnabled: true,
            isBuiltIn: false,
            sourceURL: sourceURL
        )
        addSkill(skill)
        return skill
    }

    @discardableResult
    public func importFromURL(_ urlString: String) async throws -> AssistantSkill {
        guard let rawURL = SkillMDParser.resolveRawURL(urlString) else {
            throw RemoteLLMError.invalidURL(urlString)
        }
        var request = URLRequest(url: rawURL)
        request.timeoutInterval = 20
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200 ..< 300).contains(http.statusCode) else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            throw RemoteLLMError.httpError(statusCode: code, message: String(localized: "Unable to download SKILL.md", bundle: .module))
        }
        guard let text = String(data: data, encoding: .utf8), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw RemoteLLMError.decodingError(String(localized: "Empty SKILL.md", bundle: .module))
        }
        return importFromMarkdown(text, sourceURL: urlString.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    public func buildSystemPromptFragment(pinnedSkillIDs: Set<String> = [], compactForOnDevice: Bool = false) -> String {
        let enabled = enabledSkills
        guard !enabled.isEmpty else { return "" }

        var parts: [String] = []
        if compactForOnDevice {
            let pinned = enabled.filter { pinnedSkillIDs.contains($0.id) }
            if !pinned.isEmpty {
                for skill in pinned.prefix(2) {
                    let snippet = skill.instructions.count > 500
                        ? String(skill.instructions.prefix(500)) + "…"
                        : skill.instructions
                    parts.append("[Active Skill: \(skill.name)]\n\(snippet)")
                }
            }
            return parts.joined(separator: "\n\n")
        }

        var xml = "<available_skills>\n"
        for skill in enabled.prefix(24) {
            xml += skill.xmlSummaryElement + "\n"
        }
        xml += "</available_skills>"

        parts.append("""
        Assistant Skills (reusable runbooks):
        When a task matches a skill below, call `load_skill` first to read its exact checklist before proceeding.
        \(xml)
        """)

        for skill in enabled where pinnedSkillIDs.contains(skill.id) {
            parts.append("""
            <active_skill id="\(skill.id.xmlAttributeEscaped)" name="\(skill.name.xmlAttributeEscaped)">
            \(skill.instructions)
            </active_skill>
            """)
        }
        return parts.joined(separator: "\n\n")
    }

    private func loadOrSeed() {
        if let data = defaults.data(forKey: storageKey),
           let decoded = try? JSONDecoder().decode([AssistantSkill].self, from: data)
        {
            var merged = decoded
            let existingIDs = Set(decoded.map(\.id))
            var addedNew = false
            for builtIn in builtInSkills where !existingIDs.contains(builtIn.id) {
                merged.append(builtIn)
                addedNew = true
            }
            skills = merged
            if addedNew { persist() }
            return
        }
        skills = builtInSkills
        if !skills.isEmpty {
            persist()
        }
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(skills) {
            defaults.set(data, forKey: storageKey)
        }
    }
}

// MARK: - Built-In Skill & Ask-Mode Tools

public final class LoadSkillTool: AssistantTool, @unchecked Sendable {
    public let functionName = "load_skill"
    public let displayName = String(localized: "Load Skill", bundle: .module)
    public let activeStatusText = String(localized: "Loading skill…", bundle: .module)
    public let systemImage = "wand.and.stars"
    public let groupID: String = AssistantToolGroupDescriptor.skillsGroupID
    public let access: AssistantToolAccess = .readOnly
    public let argumentOrder = ["reason", "skill"]

    public let schema = LLMToolSchema(
        name: "load_skill",
        description: "Load the full instructions of an enabled skill by its id or name.",
        inputSchema: [
            "type": "object",
            "properties": [
                "skill": ["type": "string", "description": "Skill id or name from <available_skills>"],
            ],
            "required": ["skill"],
        ]
    )

    private let lookupSkill: @MainActor @Sendable (String) -> AssistantSkill?

    public init(lookupSkill: @escaping @MainActor @Sendable (String) -> AssistantSkill?) {
        self.lookupSkill = lookupSkill
    }

    public func execute(
        _ arguments: AssistantToolArguments,
        context _: AssistantToolContext
    ) async throws -> AssistantToolOutput {
        let query = arguments.decodedJSONValue()["skill"]?.string ?? ""
        let skill = await MainActor.run { lookupSkill(query) }
        if let skill {
            return AssistantToolOutput(text: "# \(skill.name)\n\n\(skill.instructions)", isError: false)
        }
        return AssistantToolOutput(text: "Skill not found: \(query)", isError: true)
    }
}

public final class RequestAgentModeTool: AssistantTool, @unchecked Sendable {
    public let functionName = "request_agent_mode"
    public let displayName = String(localized: "Switch to Agent Mode", bundle: .module)
    public let activeStatusText = String(localized: "Requesting Agent mode…", bundle: .module)
    public let systemImage = "bolt.shield"
    public let groupID: String
    public let access: AssistantToolAccess = .readOnly
    public let argumentOrder = ["reason"]

    public let schema = LLMToolSchema(
        name: "request_agent_mode",
        description: "Ask the user for permission to switch from read-only Ask mode to Agent mode when using tools or querying live state is required.",
        inputSchema: [
            "type": "object",
            "properties": [
                "reason": ["type": "string", "description": "Short explanation of why Agent mode tools are needed"],
            ],
            "required": ["reason"],
        ]
    )

    public init(groupID: String = "default") {
        self.groupID = groupID
    }

    public func execute(
        _ arguments: AssistantToolArguments,
        context _: AssistantToolContext
    ) async throws -> AssistantToolOutput {
        let reason = arguments.decodedJSONValue()["reason"]?.string ?? ""
        return AssistantToolOutput(text: reason, isError: false)
    }
}
