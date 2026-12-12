//
//  AssistantToolSet.swift
//  AssistantKit
//
//  Freezes the exact set of tools offered at the start of an inference turn.
//  Mid-turn UI changes never break in-flight tool resolution; unknown tool names,
//  case variations, `reason` stripping, and null-key cleanup are handled cleanly.
//

import Foundation

public nonisolated struct AssistantToolSet: Sendable {
    public struct ResolvedCall: Sendable {
        public let tool: any AssistantTool
        /// Cleaned arguments JSON (with injected `reason` removed and null optionals stripped).
        public let arguments: AssistantToolArguments
        /// Model-provided reason extracted from the call, if present.
        public let reason: String?
        /// Display order for arguments in Approval & Trace sheets.
        public let argumentOrder: [String]
        /// Raw JSON as sent by the model (including `reason`).
        public let rawArgumentsJSON: String
    }

    private struct Entry: Sendable {
        let tool: any AssistantTool
        let offeredSchema: LLMToolSchema
        /// True when `AssistantToolReason` injected `reason` so it must be stripped before execution.
        let carriesInjectedReason: Bool
    }

    private let entries: [Entry]

    public static let empty = AssistantToolSet(tools: [])

    public init(tools: [any AssistantTool], injectReason: Bool = true) {
        entries = tools.map { tool in
            if injectReason, let augmented = AssistantToolReason.adding(to: tool.schema) {
                return Entry(tool: tool, offeredSchema: augmented, carriesInjectedReason: true)
            }
            return Entry(tool: tool, offeredSchema: tool.schema, carriesInjectedReason: false)
        }
    }

    public var isEmpty: Bool { entries.isEmpty }
    public var count: Int { entries.count }

    /// Wire-ready schemas offered to the LLM.
    public var schemas: [LLMToolSchema] {
        entries.map(\.offeredSchema)
    }

    public func contains(named name: String) -> Bool {
        entry(named: name) != nil
    }

    /// Resolves a model's `LLMToolCall` against the frozen tool snapshot.
    public func resolve(_ call: LLMToolCall) -> ResolvedCall? {
        guard let entry = entry(named: call.name) else { return nil }
        let rawJSON = call.argumentsJSON.allSatisfy(\.isWhitespace)
            ? "{}"
            : call.argumentsJSON

        let cleanedArgs: String
        let reason: String?
        if let data = rawJSON.data(using: .utf8),
           var dict = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        {
            if let rawReason = dict[AssistantToolReason.key] as? String {
                let trimmed = rawReason.trimmingCharacters(in: .whitespacesAndNewlines)
                reason = trimmed.isEmpty ? nil : trimmed
            } else {
                reason = nil
            }
            var mutated = false
            if entry.carriesInjectedReason, dict.removeValue(forKey: AssistantToolReason.key) != nil {
                mutated = true
            }
            let beforeCount = dict.count
            if dict.values.contains(where: { $0 is NSNull }) {
                dict = dict.filter { !($0.value is NSNull) }
                mutated = mutated || dict.count != beforeCount
            }
            if mutated,
               let out = try? JSONSerialization.data(withJSONObject: dict, options: [.sortedKeys]),
               let str = String(data: out, encoding: .utf8)
            {
                cleanedArgs = str
            } else {
                cleanedArgs = rawJSON
            }
        } else {
            reason = nil
            cleanedArgs = rawJSON
        }

        let order = AssistantToolArgumentOrder.order(schema: entry.tool.argumentOrder, arguments: rawJSON)
        return ResolvedCall(
            tool: entry.tool,
            arguments: AssistantToolArguments(json: cleanedArgs),
            reason: reason,
            argumentOrder: order,
            rawArgumentsJSON: rawJSON
        )
    }

    private func entry(named name: String) -> Entry? {
        entries.first { $0.tool.functionName == name }
            ?? entries.first { $0.tool.functionName.lowercased() == name.lowercased() }
    }

    /// Drops JSON keys with explicit `null` values so optional parameters fall back
    /// cleanly to tool defaults.
    public static func stripNullValues(from json: String) -> String {
        guard let data = json.data(using: .utf8),
              let dict = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else {
            return json
        }
        let filtered = dict.filter { !($0.value is NSNull) }
        guard filtered.count != dict.count,
              let out = try? JSONSerialization.data(withJSONObject: filtered, options: [.sortedKeys]),
              let str = String(data: out, encoding: .utf8)
        else {
            return json
        }
        return str
    }
}
