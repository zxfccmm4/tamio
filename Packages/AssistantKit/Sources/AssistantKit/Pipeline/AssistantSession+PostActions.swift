//
//  AssistantSession+PostActions.swift
//  AssistantKit
//
//  Post-turn auto-renaming, cross-session summary updates, in-place rolling
//  context compaction, and session streaming helpers.
//

import Foundation

extension AssistantSession {
    // MARK: - Post-Actions (Auto-Rename + Cross-Session Summary)

    func applyImmediateFallbackTitleIfNeeded(from userPrompt: String) {
        guard let manager,
              let conv = manager.conversation(id: conversationID),
              conv.shouldAutoRename,
              conv.title == String(localized: "New Conversation", bundle: .module)
              || conv.title == "New Conversation"
              || conv.title.isEmpty
        else { return }

        let cleaned = userPrompt
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty }) ?? userPrompt
        guard !cleaned.isEmpty else { return }
        let title = cleaned.count > 28 ? String(cleaned.prefix(28)) + "…" : cleaned
        manager.updateMetadata(conversationID) { item in
            item.title = title
        }
    }

    func schedulePostActions(using config: AIProviderConfig, apiKey: String?) {
        guard let manager, let conv = manager.conversation(id: conversationID) else { return }
        // Skip background HTTP title/summary requests when running against a custom/local backend.
        if config.customBackendID != nil { return }

        if conv.shouldAutoRename, autoTitleTask == nil {
            var sampleParts: [String] = []
            sampleParts.reserveCapacity(4)
            for msg in messages {
                guard msg.role == .user || msg.role == .assistant, !msg.isPlaceholderText else { continue }
                let trimmed = msg.trimmedText
                guard !trimmed.isEmpty else { continue }
                sampleParts.append("\(msg.role == .user ? "User" : "Assistant"): \(trimmed.prefix(260))")
                if sampleParts.count >= 4 { break }
            }
            let sample = sampleParts.joined(separator: "\n")

            if !sample.isEmpty {
                let cid = conversationID
                let titlePrompt = manager.configuration.titleGenerationSystemPrompt
                let client = remoteClient
                autoTitleTask = Task { @MainActor [weak self, weak manager] in
                    defer { self?.autoTitleTask = nil }
                    guard let raw = try? await client.completeText(
                        config: config,
                        apiKey: apiKey,
                        systemPrompt: titlePrompt,
                        userPrompt: sample,
                        maxTokens: 64
                    ), !Task.isCancelled else { return }

                    var parsedEmoji = ""
                    var parsedTitle = ""
                    for line in raw.components(separatedBy: .newlines) {
                        let t = line.trimmingCharacters(in: .whitespacesAndNewlines)
                        if t.uppercased().hasPrefix("EMOJI:") {
                            parsedEmoji = String(t.dropFirst(6)).trimmingCharacters(in: .whitespacesAndNewlines)
                        } else if t.uppercased().hasPrefix("TITLE:") {
                            parsedTitle = String(t.dropFirst(6)).trimmingCharacters(in: .whitespacesAndNewlines)
                        }
                    }
                    guard !parsedTitle.isEmpty else { return }
                    manager?.applyAutoTitle(
                        for: cid,
                        title: String(parsedTitle.prefix(40)),
                        emoji: parsedEmoji.first.map(String.init)
                    )
                }
            }
        }

        if manager.crossSessionMemoryEnabled, summaryTask == nil {
            var userCount = 0
            for msg in messages where msg.role == .user {
                userCount += 1
                if userCount >= 2 { break }
            }
            let delta = messages.count - conv.summaryMessageCount
            if userCount >= 2, delta >= 2 {
                var digestLines: [String] = []
                digestLines.reserveCapacity(20)
                for msg in messages.reversed() {
                    switch msg.role {
                    case .user:
                        guard !msg.isPlaceholderText else { continue }
                        let trimmed = msg.trimmedText
                        guard !trimmed.isEmpty else { continue }
                        digestLines.append("User: \(trimmed.prefix(500))")
                    case .assistant:
                        guard !msg.isPlaceholderText else { continue }
                        let trimmed = msg.trimmedText
                        guard !trimmed.isEmpty else { continue }
                        digestLines.append("Assistant: \(trimmed.prefix(600))")
                    case .toolCall:
                        guard let exec = msg.toolExecution else { continue }
                        let targets = exec.targets.isEmpty ? "" : " (\(exec.targets.joined(separator: ", ")))"
                        let out = exec.output.trimmingCharacters(in: .whitespacesAndNewlines)
                        digestLines.append("Tool \(exec.toolName)\(targets) [\(exec.status.rawValue)]: \(out.prefix(240))")
                    case .notice, .error:
                        continue
                    }
                    if digestLines.count >= 20 { break }
                }
                let digest = digestLines.reversed().joined(separator: "\n")
                let msgCount = messages.count
                let cid = conversationID
                let memoryPrompt = manager.configuration.memorySummarySystemPrompt
                let client = remoteClient

                summaryTask = Task { @MainActor [weak self, weak manager] in
                    defer { self?.summaryTask = nil }
                    guard let summary = try? await client.completeText(
                        config: config,
                        apiKey: apiKey,
                        systemPrompt: memoryPrompt,
                        userPrompt: String(digest.prefix(10000)),
                        maxTokens: 320
                    ), !Task.isCancelled, !summary.isEmpty else { return }

                    manager?.saveSummary(summary, messageCount: msgCount, for: cid)
                }
            }
        }
    }

    // MARK: - In-Place Rolling Context Compaction

    public func compactContextNow() {
        guard !isStreaming, !isCompactingContext, let manager,
              case let .custom(providerId) = manager.effectiveSelection(for: conversationID),
              let config = manager.resolvedProviderConfig(for: conversationID, providerId: providerId)
        else { return }
        activeTask?.cancel()
        activeTask = Task { [weak self] in
            guard let self else { return }
            let apiKey = await manager.providerStore.apiKeyAsync(for: config.id)
            _ = await compactHistoryInPlace(config: config, apiKey: apiKey, announceNotice: true)
            activeTask = nil
        }
    }

    @discardableResult
    func compactHistoryInPlace(
        config: AIProviderConfig,
        apiKey: String?,
        announceNotice: Bool
    ) async -> Bool {
        guard let manager else { return false }
        let conv = manager.conversation(id: conversationID)
        let startIndex: Int = {
            if let boundaryID = conv?.compactedUpToMessageID,
               let idx = messages.firstIndex(where: { $0.id == boundaryID })
            {
                return messages.index(after: idx)
            }
            return 0
        }()

        let rawTailCount = 6
        let availableAfterBoundary = messages.count - startIndex
        guard availableAfterBoundary >= 10 else { return false }

        var boundaryIndex = messages.count - rawTailCount - 1
        while boundaryIndex > startIndex {
            let nextIdx = boundaryIndex + 1
            if nextIdx < messages.count {
                let currentGroup = messages[boundaryIndex].turnGroupID
                let nextGroup = messages[nextIdx].turnGroupID
                if let g1 = currentGroup, g1 == nextGroup {
                    boundaryIndex -= 1
                    continue
                }
                if messages[nextIdx].role == .toolCall {
                    boundaryIndex -= 1
                    continue
                }
            }
            break
        }
        guard boundaryIndex > startIndex else { return false }

        let boundaryMessageID = messages[boundaryIndex].id
        let sliceToCompact = Array(messages[startIndex ... boundaryIndex])
        let priorSummary = conv?.compactedSummary?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let clippedInput = await Task.detached(priority: .userInitiated) { () -> String in
            let transcriptText = Self.formatMessagesForCompaction(sliceToCompact)
            guard !transcriptText.isEmpty else { return "" }
            var combinedInput = ""
            if !priorSummary.isEmpty {
                combinedInput += "[Existing Earlier Summary]\n\(priorSummary)\n\n"
            }
            combinedInput += "[New Turns to Merge]\n\(transcriptText)"
            return ConversationContextBuilder.clipPreservingHeadAndTail(combinedInput, maxChars: 120_000, headRatio: 0.4)
        }.value
        guard !clippedInput.isEmpty else { return false }

        isCompactingContext = true
        let previousStatus = activeToolStatus
        activeToolStatus = String(localized: "Compacting earlier context…", bundle: .module)
        defer {
            isCompactingContext = false
            activeToolStatus = previousStatus
        }

        guard let compacted = try? await remoteClient.completeText(
            config: config,
            apiKey: apiKey,
            systemPrompt: manager.configuration.rollingCompactionSystemPrompt,
            userPrompt: clippedInput,
            maxTokens: 1536
        ) else {
            return false
        }

        let trimmedSummary = compacted.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSummary.isEmpty else { return false }

        manager.saveCompactedSummary(trimmedSummary, upToMessageID: boundaryMessageID, for: conversationID)
        didPruneContext = false
        if announceNotice {
            appendMessage(
                AssistantChatMessage(
                    role: .notice,
                    text: String(localized: "Earlier context compacted into rolling memory to keep the session running cleanly.", bundle: .module)
                )
            )
        }
        return true
    }

    nonisolated static func formatMessagesForCompaction(_ slice: [AssistantChatMessage]) -> String {
        var lines: [String] = []
        for msg in slice {
            switch msg.role {
            case .user:
                if !msg.trimmedText.isEmpty {
                    lines.append("User: \(msg.trimmedText)")
                }
                for att in msg.attachments where att.kind != .image && att.kind != .audio {
                    let preview = ConversationContextBuilder.clipPreservingHeadAndTail(att.textContent, maxChars: 1200)
                    if !preview.isEmpty {
                        lines.append("[Attachment \(att.name)]:\n\(preview)")
                    }
                }
            case .assistant:
                if !msg.trimmedText.isEmpty, !msg.isPlaceholderText {
                    lines.append("Assistant: \(msg.trimmedText)")
                }
            case .toolCall:
                if let exec = msg.toolExecution {
                    let targets = exec.targets.isEmpty ? "" : " on [\(exec.targets.joined(separator: ", "))]"
                    let out = ConversationContextBuilder.clipPreservingHeadAndTail(
                        exec.output.trimmingCharacters(in: .whitespacesAndNewlines),
                        maxChars: 2000
                    )
                    lines.append("Tool \(exec.toolName)\(targets) (\(exec.status.rawValue)): \(out)")
                }
            case .notice, .error:
                break
            }
        }
        return lines.joined(separator: "\n\n")
    }

    // MARK: - Helpers

    nonisolated static func filterTurns(
        _ turns: [LLMConversationTurn],
        for capabilities: AssistantModelCapabilities
    ) -> [LLMConversationTurn] {
        let supportsVisual = capabilities.contains(.visual)
        let supportsAudio = capabilities.contains(.auditory)
        guard !(supportsVisual && supportsAudio) else { return turns }
        return turns.map { turn in
            if case let .user(text, images, audio) = turn {
                return .user(
                    text: text,
                    images: supportsVisual ? images : [],
                    audio: supportsAudio ? audio : []
                )
            }
            return turn
        }
    }

    nonisolated static func renumberedGeneratedAttachments(
        _ attachments: [AssistantAttachment],
        prefix: String
    ) -> [AssistantAttachment] {
        guard attachments.count > 1 else { return attachments }
        return attachments.enumerated().map { idx, att in
            var copy = att
            let ext = (copy.mimeType?.lowercased().contains("jpeg") == true || copy.mimeType?.lowercased().contains("jpg") == true)
                ? "jpg"
                : (copy.mimeType?.lowercased().contains("webp") == true ? "webp" : "png")
            copy.name = "\(prefix) \(idx + 1).\(ext)"
            return copy
        }
    }

    nonisolated static func makeImageAttachments(
        from images: [LLMImageAttachment],
        defaultNamePrefix: String
    ) -> [AssistantAttachment] {
        guard !images.isEmpty else { return [] }
        return images.enumerated().map { idx, img in
            let ext = img.mimeType.lowercased().contains("jpeg") || img.mimeType.lowercased().contains("jpg")
                ? "jpg"
                : (img.mimeType.lowercased().contains("webp") ? "webp" : "png")
            let name = images.count > 1 ? "\(defaultNamePrefix) \(idx + 1).\(ext)" : "\(defaultNamePrefix).\(ext)"
            let preview = AssistantImageProcessor.previewData(for: img.data)
            let sizeText = ByteCountFormatter.string(fromByteCount: Int64(img.data.count), countStyle: .file)
            return AssistantAttachment(
                kind: .image,
                name: name,
                imageData: img.data,
                previewImageData: preview,
                mimeType: img.mimeType,
                subtitle: sizeText
            )
        }
    }

    nonisolated static func makeToolOutputAttachments(
        images: [LLMImageAttachment],
        audio: [LLMAudioAttachment],
        toolName: String
    ) -> [AssistantAttachment] {
        var built = makeImageAttachments(from: images, defaultNamePrefix: "\(toolName) Image")
        for (idx, clip) in audio.enumerated() {
            let name = audio.count > 1 ? "\(toolName) Audio \(idx + 1).\(clip.format)" : "\(toolName) Audio.\(clip.format)"
            let sizeText = ByteCountFormatter.string(fromByteCount: Int64(clip.data.count), countStyle: .file)
            built.append(
                AssistantAttachment(
                    kind: .audio,
                    name: name,
                    audioData: clip.data,
                    audioFormat: clip.format,
                    mimeType: clip.mimeType,
                    subtitle: "\(clip.format.uppercased()) · \(sizeText)"
                )
            )
        }
        return built
    }

    func appendMessage(_ message: AssistantChatMessage) {
        messages.append(message)
        persistMessages()
    }

    func persistMessages() {
        manager?.persistMessages(messages, for: conversationID)
    }

    func beginRunToken() -> UInt64 {
        activeRunToken &+= 1
        return activeRunToken
    }

    func finishStreamingState(expectedToken: UInt64? = nil) {
        if let expectedToken, activeRunToken != expectedToken {
            return
        }
        cancelStreamSilenceTimer()
        activeToolStatus = nil
        streamText = ""
        streamReasoning = ""
        streamThinkingDuration = 0
        streamGeneratedImages = []
        thinkingStartInstant = nil
        isStreaming = false
        activeTask = nil
        pendingCarriedVersions = []
        manager?.markExecuting(conversationID, running: false)
    }
}
