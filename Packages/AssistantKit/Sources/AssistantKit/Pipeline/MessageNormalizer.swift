//
//  MessageNormalizer.swift
//  AssistantKit
//
//  Message normalization, single-source-of-truth request reconstruction,
//  and atomic token-budget pruning.
//

import Foundation

public nonisolated enum ConversationContextBuilder {
    public struct PreparedContext: Sendable {
        public let systemPrompt: String
        public let turns: [LLMConversationTurn]
        public let didPrune: Bool
        public let didCompact: Bool
        public let estimatedTokens: Int
        public let tokenBudget: Int
    }

    /// Keeps both the head (headers/context) and tail (error lines/status)
    /// when clipping long tool outputs or logs.
    public static func clipPreservingHeadAndTail(_ text: String, maxChars: Int, headRatio: Double = 0.4) -> String {
        guard maxChars > 0 else { return "" }
        // Fast O(1) path: UTF-8 byte count is always >= Character count.
        if text.utf8.count <= maxChars { return text }
        let totalCount = text.count
        guard totalCount > maxChars else { return text }
        guard maxChars > 40 else {
            return String(text.prefix(maxChars))
        }
        let omittedEstimate = 44
        let budget = max(20, maxChars - omittedEstimate)
        let clampedRatio = min(0.8, max(0.2, headRatio))
        let headCount = max(10, Int(Double(budget) * clampedRatio))
        let tailCount = max(10, budget - headCount)
        let omitted = max(0, totalCount - headCount - tailCount)
        let headEnd = text.index(text.startIndex, offsetBy: headCount)
        let tailStart = text.index(text.endIndex, offsetBy: -tailCount)
        return "\(text[..<headEnd])\n… [omitted \(omitted) chars from middle] …\n\(text[tailStart...])"
    }

    public static let contextSectionOpening = "<context>"
    public static let contextSectionClosing = "</context>"

    /// Formats a user message with a per-turn `<context>` timestamp block so volatile
    /// timestamps stay out of the system prompt and never invalidate Prompt Caching.
    public static func formatUserMessage(_ text: String, promptTimestamp: String?) -> String {
        guard let ts = promptTimestamp?.trimmingCharacters(in: .whitespacesAndNewlines), !ts.isEmpty else {
            return text
        }
        return "\(contextSectionOpening)\nCurrent Time: \(ts)\n\(contextSectionClosing)\n\n\(text)"
    }

    /// Removes a leading `<context>...</context>` block injected by `formatUserMessage`.
    public static func strippingContextSection(from text: String) -> String {
        let closing = contextSectionClosing + "\n\n"
        guard text.hasPrefix(contextSectionOpening), let end = text.range(of: closing) else {
            return text
        }
        return String(text[end.upperBound...])
    }

    public static func build(
        messages: [AssistantChatMessage],
        baseSystemPrompt: String,
        tools: [LLMToolSchema],
        tokenBudget: Int,
        compactedSummary: String? = nil,
        compactedUpToMessageID: UUID? = nil,
        includeUserMessageTimestamps: Bool = true
    ) -> PreparedContext {
        let effectiveBudget = max(4000, tokenBudget)

        var activeMessages = messages
        var effectiveSystemPrompt = baseSystemPrompt
        var didCompact = false

        if let summary = compactedSummary?.trimmingCharacters(in: .whitespacesAndNewlines),
           !summary.isEmpty,
           let boundaryID = compactedUpToMessageID,
           let boundaryIndex = messages.firstIndex(where: { $0.id == boundaryID })
        {
            let afterIndex = messages.index(after: boundaryIndex)
            if afterIndex < messages.endIndex {
                activeMessages = Array(messages[afterIndex...])
                effectiveSystemPrompt += "\n\n[Compacted earlier conversation summary]\n\(summary)"
                didCompact = true
            }
        }

        let recentWindow = 24
        let recentCutoff = max(0, activeMessages.count - recentWindow)
        let toolsTokens = tools.reduce(0) { acc, tool in
            acc + estimateTokens(tool.name) + estimateTokens(tool.description) + (tool.inputSchemaJSON.count / 4)
        }
        let baseSystemTokens = estimateTokens(effectiveSystemPrompt)

        let tier0RecentCap = min(64000, max(28000, effectiveBudget / 4))
        let tiers: [(recentCap: Int, olderCap: Int)] = [
            (tier0RecentCap, 10000),
            (24000, 3000),
            (12000, 1500),
            (6000, 800),
        ]

        // Build grouped turns and per-turn token counts ONCE at tier 0, recording raw tool outputs
        // so tighter compression tiers only re-clip oversized `.toolResult` entries incrementally.
        var toolExecByCallID: [String: (exec: AssistantToolExecution, isRecent: Bool)] = [:]
        for (idx, msg) in activeMessages.enumerated() where msg.role == .toolCall {
            if let exec = msg.toolExecution {
                toolExecByCallID[exec.callID] = (exec, idx >= recentCutoff)
            }
        }

        let rawTier0 = buildGroupedTurns(
            from: activeMessages,
            recentCutoff: recentCutoff,
            recentToolCap: tiers[0].recentCap,
            olderToolCap: tiers[0].olderCap,
            includeUserMessageTimestamps: includeUserMessageTimestamps
        )
        var normalizedTurns = normalizeTurns(rawTier0)
        var turnTokens = normalizedTurns.map(estimateTurnTokens)
        var currentTotal = baseSystemTokens + toolsTokens + turnTokens.reduce(0, +)

        if currentTotal <= effectiveBudget {
            return PreparedContext(
                systemPrompt: effectiveSystemPrompt,
                turns: normalizedTurns,
                didPrune: false,
                didCompact: didCompact,
                estimatedTokens: currentTotal,
                tokenBudget: effectiveBudget
            )
        }

        // Incrementally shrink only `.toolResult` turns that exceed each subsequent tier's cap.
        let minRecentCap = tiers.last?.recentCap ?? 6000
        let minOlderCap = tiers.last?.olderCap ?? 800
        for tier in tiers.dropFirst() {
            var anyShrinkableRemaining = false
            for idx in normalizedTurns.indices {
                guard case let .toolResult(callID, name, currentContent) = normalizedTurns[idx],
                      let meta = toolExecByCallID[callID]
                else { continue }
                let cap = max(200, meta.isRecent ? tier.recentCap : tier.olderCap)
                let finalCap = max(200, meta.isRecent ? minRecentCap : minOlderCap)
                if currentContent.utf8.count > finalCap {
                    anyShrinkableRemaining = true
                }
                guard currentContent.utf8.count > cap else { continue }
                let nextContent = formattedToolOutput(meta.exec, maxChars: cap)
                if nextContent != currentContent {
                    let nextTurn = LLMConversationTurn.toolResult(toolCallId: callID, name: name, content: nextContent)
                    let nextTokens = estimateTurnTokens(nextTurn)
                    currentTotal += nextTokens - turnTokens[idx]
                    normalizedTurns[idx] = nextTurn
                    turnTokens[idx] = nextTokens
                }
            }
            if currentTotal <= effectiveBudget {
                return PreparedContext(
                    systemPrompt: effectiveSystemPrompt,
                    turns: normalizedTurns,
                    didPrune: false,
                    didCompact: didCompact,
                    estimatedTokens: currentTotal,
                    tokenBudget: effectiveBudget
                )
            }
            if !anyShrinkableRemaining {
                break
            }
        }

        guard normalizedTurns.count > 1 else {
            return PreparedContext(
                systemPrompt: effectiveSystemPrompt,
                turns: normalizedTurns,
                didPrune: false,
                didCompact: didCompact,
                estimatedTokens: currentTotal,
                tokenBudget: effectiveBudget
            )
        }

        let upperBound = normalizedTurns.count - 1
        var evictEnd = 0
        var current = currentTotal

        while evictEnd < upperBound, current > effectiveBudget {
            current -= turnTokens[evictEnd]
            evictEnd += 1
        }

        // Atomic pairing: never leave an orphaned .toolResult after an evicted .assistant(toolCalls:).
        while evictEnd < upperBound {
            if case .toolResult = normalizedTurns[evictEnd] {
                current -= turnTokens[evictEnd]
                evictEnd += 1
            } else {
                break
            }
        }

        guard evictEnd > 0 else {
            return PreparedContext(
                systemPrompt: effectiveSystemPrompt,
                turns: normalizedTurns,
                didPrune: false,
                didCompact: didCompact,
                estimatedTokens: currentTotal,
                tokenBudget: effectiveBudget
            )
        }

        let evicted = normalizedTurns[..<evictEnd]
        let remaining = Array(normalizedTurns[evictEnd...])
        let summaryBudget = max(400, effectiveBudget / 5)
        var summaryLines: [String] = []
        var summaryTokens = 0

        for turn in evicted {
            let line: String
            switch turn {
            case let .user(text, _, _):
                line = "user: \(condensedPreview(strippingContextSection(from: text), limit: 240))"
            case let .assistant(text, _, calls, _):
                if !text.isEmpty {
                    line = "assistant: \(condensedPreview(text, limit: 260))"
                } else if !calls.isEmpty {
                    line = "tool_calls: \(calls.map(\.name).joined(separator: ", "))"
                } else {
                    continue
                }
            case let .toolResult(_, name, content):
                line = "tool(\(name)): \(condensedPreview(content, limit: 200))"
            }
            let cost = estimateTokens(line)
            guard summaryTokens + cost <= summaryBudget else { break }
            summaryLines.append(line)
            summaryTokens += cost
        }

        var updatedSystemPrompt = effectiveSystemPrompt
        if !summaryLines.isEmpty {
            let digest = """
            [Earlier conversation turns condensed due to context limit]
            \(summaryLines.joined(separator: "\n"))
            """
            let digestTokens = estimateTokens(digest)
            if current + digestTokens <= effectiveBudget {
                updatedSystemPrompt += "\n\n" + digest
                current += digestTokens
            }
        }

        return PreparedContext(
            systemPrompt: updatedSystemPrompt,
            turns: remaining,
            didPrune: true,
            didCompact: didCompact,
            estimatedTokens: current,
            tokenBudget: effectiveBudget
        )
    }

    static func buildGroupedTurns(
        from messages: [AssistantChatMessage],
        recentCutoff: Int,
        recentToolCap: Int = 28000,
        olderToolCap: Int = 10000,
        includeUserMessageTimestamps: Bool = true
    ) -> [LLMConversationTurn] {
        var turns: [LLMConversationTurn] = []
        var index = 0

        while index < messages.count {
            let msg = messages[index]
            switch msg.role {
            case .user:
                var textParts: [String] = []
                var images: [LLMImageAttachment] = []
                var audio: [LLMAudioAttachment] = []
                for attachment in msg.attachments {
                    switch attachment.kind {
                    case .contextSnapshot, .textFile:
                        let block = attachment.formattedPromptBlock()
                        if !block.isEmpty { textParts.append(block) }
                    case .image:
                        if let data = attachment.imageData {
                            images.append(LLMImageAttachment(data: data, mimeType: attachment.mimeType ?? "image/png"))
                        }
                    case .audio:
                        if let data = attachment.audioData {
                            let format = attachment.audioFormat
                                ?? attachment.mimeType.map(AssistantAudioProcessor.formatToken(fromMIMEType:))
                                ?? "wav"
                            audio.append(LLMAudioAttachment(data: data, format: format, mimeType: attachment.mimeType))
                        }
                        let block = attachment.formattedPromptBlock()
                        if !block.isEmpty { textParts.append(block) }
                    }
                }
                let trimmed = msg.trimmedText
                if !trimmed.isEmpty {
                    textParts.insert(trimmed, at: 0)
                }
                let rawCombined = textParts.joined(separator: "\n\n")
                let combinedText = includeUserMessageTimestamps
                    ? formatUserMessage(rawCombined, promptTimestamp: msg.promptTimestamp)
                    : rawCombined
                if !combinedText.isEmpty || !images.isEmpty || !audio.isEmpty {
                    turns.append(.user(text: combinedText, images: images, audio: audio))
                }
                index += 1

            case .assistant:
                let prose = msg.isPlaceholderText ? "" : msg.trimmedText
                let reasoning = msg.trimmedReasoning

                if let groupID = msg.turnGroupID {
                    let nextIndex = appendGroupedToolBatch(
                        from: messages,
                        startingAt: index + 1,
                        groupID: groupID,
                        assistantProse: prose,
                        assistantReasoning: reasoning,
                        thinkingSignature: msg.thinkingSignature,
                        recentCutoff: recentCutoff,
                        recentToolCap: recentToolCap,
                        olderToolCap: olderToolCap,
                        into: &turns
                    )
                    if nextIndex > index + 1 {
                        index = nextIndex
                        continue
                    }
                }

                if !prose.isEmpty {
                    turns.append(.assistant(text: prose, reasoning: reasoning, toolCalls: [], thinkingSignature: msg.thinkingSignature))
                } else if !reasoning.isEmpty {
                    turns.append(.assistant(text: ".", reasoning: reasoning, toolCalls: [], thinkingSignature: msg.thinkingSignature))
                }
                index += 1

            case .toolCall:
                guard let exec = msg.toolExecution else {
                    index += 1
                    continue
                }
                if let groupID = exec.turnGroupID {
                    index = appendGroupedToolBatch(
                        from: messages,
                        startingAt: index,
                        groupID: groupID,
                        assistantProse: "",
                        assistantReasoning: "",
                        thinkingSignature: nil,
                        recentCutoff: recentCutoff,
                        recentToolCap: recentToolCap,
                        olderToolCap: olderToolCap,
                        into: &turns
                    )
                    continue
                }

                let call = LLMToolCall(
                    id: exec.callID,
                    name: exec.toolName,
                    argumentsJSON: exec.displayArgumentsJSON.isEmpty ? "{}" : exec.displayArgumentsJSON,
                    extraFields: exec.extraFields
                )
                turns.append(.assistant(text: "", reasoning: "", toolCalls: [call]))
                let cap = index >= recentCutoff ? recentToolCap : olderToolCap
                turns.append(.toolResult(
                    toolCallId: exec.callID,
                    name: exec.toolName,
                    content: formattedToolOutput(exec, maxChars: cap)
                ))
                var singleImages: [LLMImageAttachment] = []
                var singleAudio: [LLMAudioAttachment] = []
                collectMultimodalAttachments(from: msg.attachments, images: &singleImages, audio: &singleAudio)
                if !singleImages.isEmpty || !singleAudio.isEmpty {
                    turns.append(.user(text: "[Attachments returned by tool]", images: singleImages, audio: singleAudio))
                }
                index += 1

            case .notice, .error:
                index += 1
            }
        }

        return turns
    }

    /// Normalizes turns so strict Anthropic & OpenAI role alternations always pass.
    public static func normalizeTurns(_ turns: [LLMConversationTurn]) -> [LLMConversationTurn] {
        var result: [LLMConversationTurn] = []
        var i = 0

        while i < turns.count {
            let turn = turns[i]
            switch turn {
            case let .user(text, images, audio):
                if case let .user(prevText, prevImages, prevAudio) = result.last {
                    let mergedText = [prevText, text].filter { !$0.isEmpty }.joined(separator: "\n\n")
                    result[result.count - 1] = .user(
                        text: mergedText,
                        images: prevImages + images,
                        audio: prevAudio + audio
                    )
                } else {
                    result.append(turn)
                }
                i += 1

            case let .assistant(_, _, calls, _) where !calls.isEmpty:
                result.append(turn)
                i += 1
                var supplied: [String: LLMConversationTurn] = [:]
                while i < turns.count, case let .toolResult(cid, _, _) = turns[i] {
                    supplied[cid] = turns[i]
                    i += 1
                }
                for call in calls {
                    if let existing = supplied[call.id] {
                        result.append(existing)
                    } else {
                        result.append(.toolResult(toolCallId: call.id, name: call.name, content: "."))
                    }
                }

            case .assistant:
                result.append(turn)
                i += 1

            case .toolResult:
                i += 1
            }
        }

        return result
    }

    private static func appendGroupedToolBatch(
        from messages: [AssistantChatMessage],
        startingAt start: Int,
        groupID: UUID,
        assistantProse: String,
        assistantReasoning: String,
        thinkingSignature: String?,
        recentCutoff: Int,
        recentToolCap: Int,
        olderToolCap: Int,
        into turns: inout [LLMConversationTurn]
    ) -> Int {
        var groupedCalls: [LLMToolCall] = []
        var groupedResults: [(id: String, name: String, content: String)] = []
        var toolImages: [LLMImageAttachment] = []
        var toolAudio: [LLMAudioAttachment] = []
        var cursor = start
        while cursor < messages.count,
              messages[cursor].role == .toolCall,
              let exec = messages[cursor].toolExecution,
              exec.turnGroupID == groupID
        {
            let argsJSON = exec.displayArgumentsJSON.isEmpty ? "{}" : exec.displayArgumentsJSON
            groupedCalls.append(
                LLMToolCall(
                    id: exec.callID,
                    name: exec.toolName,
                    argumentsJSON: argsJSON,
                    extraFields: exec.extraFields
                )
            )
            let cap = cursor >= recentCutoff ? recentToolCap : olderToolCap
            groupedResults.append((exec.callID, exec.toolName, formattedToolOutput(exec, maxChars: cap)))
            collectMultimodalAttachments(from: messages[cursor].attachments, images: &toolImages, audio: &toolAudio)
            cursor += 1
        }
        guard !groupedCalls.isEmpty else { return start }
        turns.append(
            .assistant(
                text: assistantProse,
                reasoning: assistantReasoning,
                toolCalls: groupedCalls,
                thinkingSignature: thinkingSignature
            )
        )
        for res in groupedResults {
            turns.append(.toolResult(toolCallId: res.id, name: res.name, content: res.content))
        }
        if !toolImages.isEmpty || !toolAudio.isEmpty {
            turns.append(.user(text: "[Attachments returned by tool]", images: toolImages, audio: toolAudio))
        }
        return cursor
    }

    private static func collectMultimodalAttachments(
        from attachments: [AssistantAttachment],
        images: inout [LLMImageAttachment],
        audio: inout [LLMAudioAttachment]
    ) {
        for att in attachments {
            switch att.kind {
            case .image:
                if let data = att.imageData, !data.isEmpty {
                    images.append(LLMImageAttachment(data: data, mimeType: att.mimeType ?? "image/png"))
                }
            case .audio:
                if let data = att.audioData, !data.isEmpty {
                    let format = att.audioFormat
                        ?? att.mimeType.map(AssistantAudioProcessor.formatToken(fromMIMEType:))
                        ?? "wav"
                    audio.append(LLMAudioAttachment(data: data, format: format, mimeType: att.mimeType))
                }
            case .contextSnapshot, .textFile:
                break
            }
        }
    }

    private static func formattedToolOutput(_ exec: AssistantToolExecution, maxChars: Int) -> String {
        let cap = max(200, maxChars)
        let raw = exec.output.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.isEmpty {
            switch exec.status {
            case .denied:
                return "The user denied this call. Do not retry it unless asked."
            case .cancelled:
                return "Cancelled by user."
            case .failed:
                return "Tool failed with no output."
            case .running, .succeeded:
                return "Tool completed with no output."
            }
        }
        return clipPreservingHeadAndTail(raw, maxChars: cap)
    }

    /// Compact conversation history digest for on-device Apple Intelligence (4096-token window).
    public static func buildOnDeviceHistoryDigest(from messages: [AssistantChatMessage], maxChars: Int = 2400) -> String {
        guard !messages.isEmpty else { return "" }
        var lines: [String] = []
        lines.reserveCapacity(12)
        var used = 0
        var collected = 0

        for msg in messages.reversed() {
            if collected >= 12 { break }
            let entry: String
            switch msg.role {
            case .user:
                guard !msg.isPlaceholderText else { continue }
                let trimmed = msg.trimmedText
                guard !trimmed.isEmpty else { continue }
                entry = "User: \(singleLineBounded(trimmed, limit: 360))"
            case .assistant:
                guard !msg.isPlaceholderText else { continue }
                let trimmed = msg.trimmedText
                guard !trimmed.isEmpty else { continue }
                entry = "Assistant: \(singleLineBounded(trimmed, limit: 360))"
            case .toolCall:
                guard let exec = msg.toolExecution else { continue }
                let targets = exec.targets.isEmpty ? "" : "[\(exec.targets.joined(separator: ","))]"
                let shortOut = singleLineBounded(exec.output.trimmingCharacters(in: .whitespacesAndNewlines), limit: 160)
                entry = "Tool(\(exec.toolName)\(targets), \(exec.status.rawValue)): \(shortOut)"
            case .notice, .error:
                continue
            }
            collected += 1
            let entryLen = entry.count
            if used + entryLen > maxChars { break }
            lines.append(entry)
            used += entryLen
        }
        guard !lines.isEmpty else { return "" }
        return "Previous conversation context:\n" + lines.reversed().joined(separator: "\n")
    }

    private static func singleLineBounded(_ text: String, limit: Int) -> String {
        guard !text.isEmpty else { return "" }
        var out = ""
        out.reserveCapacity(min(text.utf8.count, limit + 4))
        var count = 0
        var truncated = false
        for ch in text {
            if count >= limit {
                truncated = true
                break
            }
            out.append(ch == "\n" || ch == "\r\n" ? " " : ch)
            count += 1
        }
        if truncated {
            out.append("…")
        }
        return out
    }

    /// CJK-aware lightweight token estimator (~1 token/CJK char, ~1 token/3.8 ASCII chars).
    public static func estimateTokens(_ text: String) -> Int {
        guard !text.isEmpty else { return 0 }
        var cjkCount = 0
        var otherCount = 0
        let countUTF8: (UnsafeBufferPointer<UInt8>) -> Void = { buf in
            let n = buf.count
            var i = 0
            while i < n {
                let b = buf[i]
                if b < 0x80 {
                    otherCount += 1
                    i += 1
                } else if b < 0xC0 {
                    i += 1
                } else if b < 0xE2 {
                    otherCount += 1
                    i += (b < 0xE0) ? 2 : 3
                } else if b == 0xE2 {
                    // U+2E80 encodes as E2 BA 80 in UTF-8.
                    if i + 1 < n, buf[i + 1] >= 0xBA {
                        cjkCount += 1
                    } else {
                        otherCount += 1
                    }
                    i += 3
                } else if b < 0xF0 {
                    cjkCount += 1
                    i += 3
                } else {
                    cjkCount += 1
                    i += 4
                }
            }
        }
        if text.utf8.withContiguousStorageIfAvailable(countUTF8) == nil {
            for scalar in text.unicodeScalars {
                if scalar.value >= 0x2E80 {
                    cjkCount += 1
                } else {
                    otherCount += 1
                }
            }
        }
        return cjkCount + max(1, (otherCount + 3) / 4)
    }

    private static func estimateTurnTokens(_ turn: LLMConversationTurn) -> Int {
        switch turn {
        case let .user(text, images, audio):
            return 6 + estimateTokens(text) + images.count * 768 + audio.count * 512
        case let .assistant(text, _, calls, _):
            let callsCost = calls.reduce(0) { $0 + 12 + estimateTokens($1.name) + estimateTokens($1.argumentsJSON) }
            return 6 + estimateTokens(text) + callsCost
        case let .toolResult(_, name, content):
            return 10 + estimateTokens(name) + estimateTokens(content)
        }
    }

    private static func condensedPreview(_ text: String, limit: Int) -> String {
        guard !text.isEmpty, limit > 0 else { return "" }
        var lines: [String] = []
        lines.reserveCapacity(3)
        var totalChars = 0
        var cursor = text.startIndex

        while cursor < text.endIndex && lines.count < 3 && totalChars <= limit {
            var lineEnd = cursor
            while lineEnd < text.endIndex, !text[lineEnd].isNewline {
                lineEnd = text.index(after: lineEnd)
            }
            let rawSlice = text[cursor ..< lineEnd]
            let trimmed = rawSlice.trimmingCharacters(in: .whitespaces)
            if !trimmed.isEmpty {
                lines.append(trimmed)
                totalChars += trimmed.count + (lines.count > 1 ? 3 : 0)
            }
            if lineEnd < text.endIndex {
                cursor = text.index(after: lineEnd)
            } else {
                break
            }
        }

        let compact = lines.joined(separator: " | ")
        if compact.utf8.count <= limit { return compact }
        if let cut = compact.index(compact.startIndex, offsetBy: limit, limitedBy: compact.endIndex),
           cut < compact.endIndex
        {
            return String(compact[..<cut]) + "…"
        }
        return compact
    }

    /// Exports a conversation cleanly as a shareable Markdown transcript.
    public static func exportMarkdown(conversation: AssistantConversation, messages: [AssistantChatMessage]) -> String {
        let createdStr = conversation.createdAt.formatted(date: .abbreviated, time: .shortened)
        let updatedStr = conversation.updatedAt.formatted(date: .abbreviated, time: .shortened)

        var out: [String] = [
            "# \(conversation.icon) \(conversation.title)",
            "",
            "- Created: \(createdStr)",
            "- Updated: \(updatedStr)",
            "",
            "---",
            "",
        ]
        out.reserveCapacity(messages.count * 2 + 8)

        for msg in messages {
            switch msg.role {
            case .user:
                var section = "## User\n\n\(msg.text)"
                if !msg.attachments.isEmpty {
                    let names = msg.attachments.map(\.name).joined(separator: ", ")
                    section += "\n\n*Attachments: \(names)*"
                }
                out.append(section + "\n")
            case .assistant:
                let reasoning = msg.trimmedReasoning
                if !reasoning.isEmpty {
                    out.append("<details><summary>Thinking</summary>\n\n\(reasoning)\n\n</details>\n")
                }
                if !msg.isPlaceholderText {
                    let body = msg.trimmedText
                    if !body.isEmpty {
                        out.append("## Assistant\n\n\(body)\n")
                    }
                }
            case .toolCall:
                if let exec = msg.toolExecution {
                    let targets = exec.targets.isEmpty ? "" : " (\(exec.targets.joined(separator: ", ")))"
                    let reason = exec.reason.map { " — \($0)" } ?? ""
                    out.append("> **Tool**: `\(exec.toolName)`\(targets)\(reason) · \(exec.status.rawValue) (\(exec.durationMs) ms)\n")
                    let snippet: String = if exec.output.utf8.count > 1200,
                                             let cut = exec.output.index(exec.output.startIndex, offsetBy: 1200, limitedBy: exec.output.endIndex),
                                             cut < exec.output.endIndex
                    {
                        String(exec.output[..<cut]) + "\n…"
                    } else {
                        exec.output
                    }
                    if !snippet.isEmpty {
                        out.append("```\n\(snippet)\n```\n")
                    }
                }
            case .notice:
                out.append("*\(msg.text)*\n")
            case .error:
                out.append("> **Error**: \(msg.text)\n")
            }
        }
        return out.joined(separator: "\n")
    }
}
