//
//  AssistantChatTemplate.swift
//  AssistantKit
//
//  Reusable conversation role/prompt templates inspired by FlowDown's
//  `ChatTemplate` and `ChatTemplateManager`.
//

import Foundation
import Observation

public nonisolated struct AssistantChatTemplate: Identifiable, Codable, Equatable, Hashable, Sendable {
    public let id: UUID
    public var name: String
    public var icon: String
    public var systemPrompt: String
    public var inheritDefaultPrompt: Bool
    public var isBuiltIn: Bool

    public init(
        id: UUID = UUID(),
        name: String,
        icon: String = "💬",
        systemPrompt: String,
        inheritDefaultPrompt: Bool = true,
        isBuiltIn: Bool = false
    ) {
        self.id = id
        self.name = name
        self.icon = icon
        self.systemPrompt = systemPrompt
        self.inheritDefaultPrompt = inheritDefaultPrompt
        self.isBuiltIn = isBuiltIn
    }

    public static var defaultTemplates: [AssistantChatTemplate] {
        [
            AssistantChatTemplate(
                id: UUID(uuidString: "A1000000-0000-0000-0000-000000000001")!,
                name: String(localized: "Code Reviewer", bundle: .module),
                icon: "🔍",
                systemPrompt: String(
                    localized: "Focus on correctness, edge cases, concurrency hazards, and minimal actionable diffs. Lead with the highest-impact findings first.",
                    bundle: .module
                ),
                inheritDefaultPrompt: true,
                isBuiltIn: true
            ),
            AssistantChatTemplate(
                id: UUID(uuidString: "A1000000-0000-0000-0000-000000000002")!,
                name: String(localized: "Technical Writer", bundle: .module),
                icon: "✍️",
                systemPrompt: String(
                    localized: "Write clear, concise, structured documentation with concrete examples and scannable headings. Avoid filler and jargon.",
                    bundle: .module
                ),
                inheritDefaultPrompt: true,
                isBuiltIn: true
            ),
            AssistantChatTemplate(
                id: UUID(uuidString: "A1000000-0000-0000-0000-000000000003")!,
                name: String(localized: "Translator", bundle: .module),
                icon: "🌐",
                systemPrompt: String(
                    localized: "Translate naturally while preserving technical terms, code blocks, and tone. Provide only the polished translation unless asked for notes.",
                    bundle: .module
                ),
                inheritDefaultPrompt: false,
                isBuiltIn: true
            ),
        ]
    }
}

@MainActor
@Observable
public final class AssistantChatTemplateStore {
    public private(set) var templates: [AssistantChatTemplate] = []

    private let storageKey: String
    private let defaults: UserDefaults

    public init(
        storageNamespace: String = AssistantConfiguration.default.storageNamespace,
        builtInTemplates: [AssistantChatTemplate] = AssistantChatTemplate.defaultTemplates,
        defaults: UserDefaults = .standard
    ) {
        storageKey = "\(storageNamespace).chatTemplates.v1"
        self.defaults = defaults

        if let data = defaults.data(forKey: storageKey),
           let decoded = try? JSONDecoder().decode([AssistantChatTemplate].self, from: data)
        {
            templates = decoded
        } else {
            templates = builtInTemplates
        }
    }

    public func template(id: UUID) -> AssistantChatTemplate? {
        templates.first { $0.id == id }
    }

    @discardableResult
    public func upsert(_ template: AssistantChatTemplate) -> AssistantChatTemplate {
        if let idx = templates.firstIndex(where: { $0.id == template.id }) {
            templates[idx] = template
        } else {
            templates.append(template)
        }
        persist()
        return template
    }

    public func delete(id: UUID) {
        templates.removeAll { $0.id == id }
        persist()
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(templates) else { return }
        defaults.set(data, forKey: storageKey)
    }
}
