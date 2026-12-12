//
//  AssistantSession.swift
//  AssistantKit
//
//  Single-conversation runtime session managing message state, live streaming
//  via `BalancedEmitter`, thinking duration, `AssistantApprovalGate`, multi-round
//  tool execution, in-place rewrite/retry/fork, rolling context compaction,
//  and Apple FoundationModels on-device / PCC inference.
//

import Foundation
import Observation
#if canImport(FoundationModels)
    import FoundationModels
#endif

// MARK: - Task-Local Execution Context

public enum AssistantTaskContext {
    @TaskLocal public static var conversationID: UUID?
    @TaskLocal public static var toolReason: String?
    @TaskLocal public static var toolArgumentsJSON: String?
    @TaskLocal public static var toolArgumentOrder: [String]?
}

// MARK: - Single Conversation Runtime Session

@MainActor
@Observable
public final class AssistantSession {
    public let conversationID: UUID
    public let approvalGate = AssistantApprovalGate()

    public internal(set) var messages: [AssistantChatMessage] {
        didSet {
            messageRevision &+= 1
            refreshDerivedMessageState()
        }
    }

    /// Cached most-recent running prominent operation, updated only when `messages` changes.
    public internal(set) var activeOperation: AssistantActivitySummary.Operation?
    /// Cached visibility flag so panel views do not scan `messages` on every render.
    public internal(set) var hasVisibleMessages = false
    public internal(set) var streamText = ""
    public internal(set) var streamReasoning = ""
    public internal(set) var streamThinkingDuration: TimeInterval = 0
    /// Live preview attachments generated mid-stream (e.g., streaming image generation).
    public internal(set) var streamGeneratedImages: [AssistantAttachment] = []
    public internal(set) var isStreaming = false
    public internal(set) var activeToolStatus: String?
    public internal(set) var didPruneContext = false
    public internal(set) var lastEstimatedTokens: Int = 0
    /// Most recent provider-reported token usage (prompt, completion, cached) in this session.
    public internal(set) var lastTokenUsage: LLMTokenUsage?
    public internal(set) var isCompactingContext = false
    public internal(set) var canContinueAfterToolLimit = false
    /// Set when the model in read-only Ask mode requests switching to Agent mode.
    public internal(set) var pendingAgentModeReason: String?
    /// Non-nil while an in-place `AssistantRewriteAction` is streaming into a message.
    public internal(set) var rewritingMessageID: UUID?
    /// True while historical messages for this conversation are loading asynchronously from disk.
    public internal(set) var isLoadingMessages = false
    /// Session-scoped 1-based reference URL table used by `AssistantCitationResolver`
    /// to link `[^1]` / `[^1, 2]` citations returned by search/retrieval tools.
    public internal(set) var linkedReferences: [Int: String] = [:]

    /// Stable message ID for the live streaming assistant prose row.
    public let liveStreamMessageID = UUID()

    weak var manager: AssistantManager?
    let remoteClient: RemoteLLMClient
    var activeTask: Task<Void, Never>?
    @ObservationIgnored var activeRunToken: UInt64 = 0
    var thinkingStartInstant: ContinuousClock.Instant?
    @ObservationIgnored var liveStreamStartDate = Date()
    var onDeviceSessionBox: AnyObject?
    var onDeviceExchangeCount = 0
    /// Reply versions captured before a regenerate/retry to carry onto the replacement reply.
    @ObservationIgnored var pendingCarriedVersions: [AssistantReplyVersion] = []
    /// Fires a subtle "Waiting for response…" indicator if streaming stalls > 2.5s without progress.
    @ObservationIgnored var streamSilenceTask: Task<Void, Never>?
    @ObservationIgnored var lastStreamProgressInstant: ContinuousClock.Instant = .now
    @ObservationIgnored var autoTitleTask: Task<Void, Never>?
    @ObservationIgnored var summaryTask: Task<Void, Never>?
    @ObservationIgnored var referenceIndexByURL: [String: Int] = [:]
    @ObservationIgnored var nextReferenceIndex: Int = 1
    static let streamSilenceDelay: Duration = .milliseconds(2500)

    static let promptTimestampFormatter: DateFormatter = {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyy-MM-dd HH:mm"
        return df
    }()

    // Cached settled projection to avoid rescanning historical messages on every streaming token.
    @ObservationIgnored var messageRevision: Int = 0
    @ObservationIgnored private var cachedSettledRevision: Int = -1
    @ObservationIgnored private var cachedSettledShowsInlineSteps: Bool = false
    @ObservationIgnored private var cachedSettledOperationNames: Set<String> = []
    @ObservationIgnored private var cachedSettledSnapshot: AssistantTranscriptBuilder.SettledSnapshot?

    public init(
        conversationID: UUID,
        messages: [AssistantChatMessage],
        manager: AssistantManager,
        remoteClient: RemoteLLMClient = RemoteLLMClient(),
        isLoadingMessages: Bool = false
    ) {
        self.conversationID = conversationID
        let sanitized = Self.sanitizeInterruptedToolExecutions(messages)
        self.messages = sanitized.messages
        self.manager = manager
        self.remoteClient = remoteClient
        self.isLoadingMessages = isLoadingMessages
        refreshDerivedMessageState()
        if sanitized.didChange {
            persistMessages()
        }
    }

    func hydrateMessagesFromDisk(_ loaded: [AssistantChatMessage]) {
        isLoadingMessages = false
        if messages.isEmpty, !loaded.isEmpty {
            let sanitized = Self.sanitizeInterruptedToolExecutions(loaded)
            messages = sanitized.messages
            if sanitized.didChange {
                persistMessages()
            }
        }
    }

    /// Marks any persisted `.toolCall` still stuck in `.running` (e.g. after an app crash)
    /// as `.failed` so stale spinners never persist across launches.
    public nonisolated static func sanitizeInterruptedToolExecutions(
        _ input: [AssistantChatMessage]
    ) -> (messages: [AssistantChatMessage], didChange: Bool) {
        var output = input
        var changed = false
        for idx in output.indices {
            if output[idx].role == .toolCall, output[idx].toolExecution?.isRunning == true {
                output[idx].toolExecution?.status = .failed
                output[idx].toolExecution?.isError = true
                if output[idx].toolExecution?.output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true {
                    output[idx].toolExecution?.output = String(localized: "Tool call was interrupted.", bundle: .module)
                }
                changed = true
            }
        }
        return (output, changed)
    }

    func refreshDerivedMessageState() {
        let nextVisible = messages.contains(where: \.hasVisibleContent)
        if hasVisibleMessages != nextVisible {
            hasVisibleMessages = nextVisible
        }
        let opToolNames = manager?.configuration.operationToolNames ?? []
        var nextActiveOp: AssistantActivitySummary.Operation?
        if !opToolNames.isEmpty {
            for msg in messages.reversed() {
                guard msg.role == .toolCall,
                      let exec = msg.toolExecution,
                      exec.isRunning,
                      opToolNames.contains(exec.toolName)
                else { continue }
                nextActiveOp = AssistantActivitySummary.Operation.from(
                    id: "tool.\(msg.id.uuidString)",
                    title: msg.text.isEmpty ? exec.toolName : msg.text,
                    execution: exec,
                    operationToolNames: opToolNames
                )
                break
            }
        }
        if activeOperation != nextActiveOp {
            activeOperation = nextActiveOp
        }
        let latestUsage = messages.last(where: { $0.role == .assistant && $0.tokenUsage != nil })?.tokenUsage
        if lastTokenUsage != latestUsage {
            lastTokenUsage = latestUsage
        }
    }

    // MARK: - Transcript View Model Projection

    /// Cached projection of persisted historical messages only. Never observes streaming state.
    public func settledSnapshot(showsInlineSteps: Bool) -> AssistantTranscriptBuilder.SettledSnapshot {
        let opNames = manager?.configuration.operationToolNames ?? []
        let currentMessages = messages
        if let cached = cachedSettledSnapshot,
           cachedSettledRevision == messageRevision,
           cachedSettledShowsInlineSteps == showsInlineSteps,
           cachedSettledOperationNames == opNames
        {
            return cached
        }
        let built = AssistantTranscriptBuilder.buildSettled(
            messages: currentMessages,
            showsInlineSteps: showsInlineSteps,
            operationToolNames: opNames
        )
        cachedSettledSnapshot = built
        cachedSettledRevision = messageRevision
        cachedSettledShowsInlineSteps = showsInlineSteps
        cachedSettledOperationNames = opNames
        return built
    }

    /// Dynamic tail entries only (trailing activity + active stream) for isolated SwiftUI updates.
    public func liveTailEntries(showsInlineSteps: Bool) -> [AssistantTranscriptEntry] {
        let opNames = manager?.configuration.operationToolNames ?? []
        let settled = settledSnapshot(showsInlineSteps: showsInlineSteps)
        return AssistantTranscriptBuilder.buildLiveTail(
            from: settled,
            isStreaming: isStreaming,
            streamText: streamText,
            streamReasoning: streamReasoning,
            streamThinkingDuration: streamThinkingDuration,
            activeToolStatus: activeToolStatus,
            showsInlineSteps: showsInlineSteps,
            operationToolNames: opNames,
            streamingMessageID: liveStreamMessageID,
            streamingTimestamp: liveStreamStartDate,
            streamAttachments: streamGeneratedImages
        )
    }

    public func transcriptEntries(showsInlineSteps: Bool) -> [AssistantTranscriptEntry] {
        let opNames = manager?.configuration.operationToolNames ?? []
        let settled = settledSnapshot(showsInlineSteps: showsInlineSteps)
        return AssistantTranscriptBuilder.appendLive(
            to: settled,
            isStreaming: isStreaming,
            streamText: streamText,
            streamReasoning: streamReasoning,
            streamThinkingDuration: streamThinkingDuration,
            activeToolStatus: activeToolStatus,
            showsInlineSteps: showsInlineSteps,
            operationToolNames: opNames,
            streamingMessageID: liveStreamMessageID,
            streamingTimestamp: liveStreamStartDate,
            streamAttachments: streamGeneratedImages
        )
    }

    /// Recent prominent tool operations in this session (newest last).
    public func recentOperations(limit: Int = 6) -> [AssistantActivitySummary.Operation] {
        let opNames = manager?.configuration.operationToolNames ?? []
        guard !opNames.isEmpty, limit > 0 else { return [] }
        var ops: [AssistantActivitySummary.Operation] = []
        ops.reserveCapacity(limit)
        for msg in messages.reversed() {
            guard msg.role == .toolCall,
                  let exec = msg.toolExecution,
                  opNames.contains(exec.toolName)
            else { continue }
            let op = AssistantActivitySummary.Operation.from(
                id: "tool.\(msg.id.uuidString)",
                title: msg.text.isEmpty ? exec.toolName : msg.text,
                execution: exec,
                operationToolNames: opNames
            )
            ops.append(op)
            if ops.count >= limit { break }
        }
        return ops.reversed()
    }

    // MARK: - Reference URL Registry (Citations)

    /// Registers a reference URL in this session's citation table (deduplicating identical URLs)
    /// and returns its 1-based citation index.
    @discardableResult
    public func registerReferenceURL(_ urlString: String) -> Int {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        if let existing = referenceIndexByURL[trimmed] {
            return existing
        }
        let assigned = nextReferenceIndex
        nextReferenceIndex += 1
        referenceIndexByURL[trimmed] = assigned
        linkedReferences[assigned] = trimmed
        return assigned
    }

    /// Registers multiple reference URLs and returns their assigned 1-based citation indices.
    @discardableResult
    public func registerReferenceURLs(_ urls: [String]) -> [Int] {
        var indices: [Int] = []
        indices.reserveCapacity(urls.count)
        var pendingAdds: [(Int, String)] = []
        for raw in urls {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if let existing = referenceIndexByURL[trimmed] {
                indices.append(existing)
            } else {
                let assigned = nextReferenceIndex
                nextReferenceIndex += 1
                referenceIndexByURL[trimmed] = assigned
                pendingAdds.append((assigned, trimmed))
                indices.append(assigned)
            }
        }
        if !pendingAdds.isEmpty {
            var updated = linkedReferences
            for (idx, url) in pendingAdds {
                updated[idx] = url
            }
            linkedReferences = updated
        }
        return indices
    }

    public func clearLinkedReferences() {
        referenceIndexByURL.removeAll()
        nextReferenceIndex = 1
        linkedReferences.removeAll()
    }

    func cancelBackgroundTasks() {
        autoTitleTask?.cancel()
        autoTitleTask = nil
        summaryTask?.cancel()
        summaryTask = nil
    }

    func resolveCitationsIfNeeded(_ text: String) -> String {
        guard !text.isEmpty, !linkedReferences.isEmpty else { return text }
        return AssistantCitationResolver.resolve(in: text, references: linkedReferences)
    }

    // MARK: - Message Mutations

    public func send(_ rawText: String, attachments: [AssistantAttachment] = []) {
        var text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || !attachments.isEmpty, !isStreaming else { return }
        if text.isEmpty, !attachments.isEmpty {
            text = String(localized: "Attached \(attachments.count) Documents", bundle: .module)
        }
        pendingAgentModeReason = nil
        pendingCarriedVersions = []
        manager?.freezeSystemPromptIfNeeded(for: conversationID)
        let promptTS: String? = (manager?.includeDynamicSystemInfo == true)
            ? Self.promptTimestampFormatter.string(from: Date())
            : nil
        appendMessage(
            AssistantChatMessage(
                role: .user,
                text: text,
                attachments: attachments,
                promptTimestamp: promptTS
            )
        )
        if let manager, manager.hasUnsupportedVisualAttachments(attachments, for: conversationID) {
            appendMessage(
                AssistantChatMessage(
                    role: .notice,
                    text: String(
                        localized: "The selected model does not support image inputs. Switch to a vision-capable model to analyze attached images.",
                        bundle: .module
                    )
                )
            )
        }
        if let manager, manager.hasUnsupportedAudioAttachments(attachments, for: conversationID) {
            appendMessage(
                AssistantChatMessage(
                    role: .notice,
                    text: String(
                        localized: "The selected model does not support audio inputs. Switch to an audio-capable model to analyze attached audio.",
                        bundle: .module
                    )
                )
            )
        }
        applyImmediateFallbackTitleIfNeeded(from: text.isEmpty ? (attachments.first?.name ?? "") : text)
        startInference()
    }

    public func switchToAgentModeAndRetry() {
        guard !isStreaming else { return }
        pendingAgentModeReason = nil
        manager?.setInteractionMode(.agent, for: conversationID)
        regenerateLastReply()
    }

    public func dismissAgentModePrompt() {
        pendingAgentModeReason = nil
    }

    public func regenerateLastReply() {
        guard !isStreaming, let userIdx = messages.lastIndex(where: { $0.role == .user }) else { return }
        pendingCarriedVersions = capturePreviousVersions(afterUserIndex: userIdx, preferredTargetID: nil)
        if userIdx + 1 < messages.count {
            messages.removeSubrange((userIdx + 1)...)
        }
        onDeviceSessionBox = nil
        persistMessages()
        startInference()
    }

    public func retry(from messageID: UUID) {
        guard !isStreaming,
              let targetIdx = messages.firstIndex(where: { $0.id == messageID }),
              let userIdx = messages[...targetIdx].lastIndex(where: { $0.role == .user })
        else { return }
        pendingCarriedVersions = capturePreviousVersions(afterUserIndex: userIdx, preferredTargetID: messageID)
        if userIdx + 1 < messages.count {
            messages.removeSubrange((userIdx + 1)...)
        }
        invalidateCompactionIfBoundaryRemoved()
        onDeviceSessionBox = nil
        persistMessages()
        startInference()
    }

    /// Restores a previously saved version of an assistant reply, archiving the current
    /// version into `previousVersions` so switching is always non-destructive.
    public func restorePreviousVersion(id versionID: UUID, for messageID: UUID) {
        guard !isStreaming,
              let idx = messages.firstIndex(where: { $0.id == messageID && $0.role == .assistant }),
              let verIdx = messages[idx].previousVersions.firstIndex(where: { $0.id == versionID })
        else { return }

        var updated = messages[idx]
        var versions = updated.previousVersions
        let selected = versions.remove(at: verIdx)
        if let currentSnapshot = makeReplyVersion(from: updated) {
            versions.insert(currentSnapshot, at: 0)
        }

        updated.text = selected.text
        updated.reasoning = selected.reasoning
        updated.thinkingDuration = selected.thinkingDuration
        updated.thinkingSignature = selected.thinkingSignature
        updated.isPlaceholderText = false
        if let model = selected.modelLabel {
            updated.modelLabel = model
        }
        updated.tokenUsage = selected.tokenUsage
        updated.timestamp = selected.createdAt
        updated.previousVersions = AssistantReplyVersion.normalized(versions)
        messages[idx] = updated

        onDeviceSessionBox = nil
        persistMessages()
    }

    func makeReplyVersion(from message: AssistantChatMessage) -> AssistantReplyVersion? {
        guard message.role == .assistant,
              !message.isPlaceholderText,
              !message.trimmedText.isEmpty
        else { return nil }
        return AssistantReplyVersion(
            text: message.text,
            reasoning: message.reasoning,
            thinkingDuration: message.thinkingDuration,
            thinkingSignature: message.thinkingSignature,
            modelLabel: message.modelLabel,
            tokenUsage: message.tokenUsage,
            createdAt: message.timestamp
        )
    }

    func capturePreviousVersions(afterUserIndex userIdx: Int, preferredTargetID: UUID?) -> [AssistantReplyVersion] {
        var replaced: AssistantChatMessage?
        if let preferredTargetID,
           let triggered = messages.first(where: { $0.id == preferredTargetID && $0.role == .assistant })
        {
            replaced = triggered
        } else if userIdx + 1 < messages.count {
            for msg in messages[(userIdx + 1)...] {
                if msg.role == .user { break }
                if msg.role == .assistant,
                   makeReplyVersion(from: msg) != nil || !msg.previousVersions.isEmpty
                {
                    replaced = msg
                }
            }
        }
        guard let replaced else { return [] }
        var versions = replaced.previousVersions
        if let current = makeReplyVersion(from: replaced) {
            versions.insert(current, at: 0)
        }
        return AssistantReplyVersion.normalized(versions)
    }

    func consumeCarriedVersions() -> [AssistantReplyVersion] {
        guard !pendingCarriedVersions.isEmpty else { return [] }
        let carried = pendingCarriedVersions
        pendingCarriedVersions = []
        return carried
    }

    public func retryAfterError() {
        guard !isStreaming else { return }
        while let last = messages.last, last.role == .error {
            messages.removeLast()
        }
        guard !messages.isEmpty else { return }
        canContinueAfterToolLimit = false
        onDeviceSessionBox = nil
        persistMessages()
        startInference()
    }

    public func continueExecution() {
        guard !isStreaming else { return }
        canContinueAfterToolLimit = false
        while let last = messages.last, last.role == .notice {
            messages.removeLast()
        }
        guard !messages.isEmpty else { return }
        persistMessages()
        startInference()
    }

    public func editAndResend(messageID: UUID, newText: String, newAttachments: [AssistantAttachment]? = nil) {
        let trimmed = newText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isStreaming,
              let index = messages.firstIndex(where: { $0.id == messageID && $0.role == .user })
        else { return }
        var updatedList = messages
        updatedList[index].text = trimmed
        if let newAttachments {
            updatedList[index].attachments = newAttachments
        }
        updatedList[index].timestamp = Date()
        if index + 1 < updatedList.count {
            updatedList.removeSubrange((index + 1)...)
        }
        messages = updatedList
        invalidateCompactionIfBoundaryRemoved()
        onDeviceSessionBox = nil
        persistMessages()
        startInference()
    }

    @discardableResult
    public func popForComposerEdit(messageID: UUID) -> (text: String, attachments: [AssistantAttachment])? {
        guard !isStreaming,
              let index = messages.firstIndex(where: { $0.id == messageID && $0.role == .user })
        else { return nil }
        let extracted = (messages[index].text, messages[index].attachments)
        messages.removeSubrange(index...)
        invalidateCompactionIfBoundaryRemoved()
        onDeviceSessionBox = nil
        persistMessages()
        return extracted
    }

    public func deleteMessage(_ id: UUID) {
        guard !isStreaming else { return }
        messages.removeAll { $0.id == id }
        invalidateCompactionIfBoundaryRemoved()
        onDeviceSessionBox = nil
        persistMessages()
    }

    public func deleteMessageAndAfter(_ id: UUID) {
        guard !isStreaming, let index = messages.firstIndex(where: { $0.id == id }) else { return }
        messages.removeSubrange(index...)
        invalidateCompactionIfBoundaryRemoved()
        onDeviceSessionBox = nil
        persistMessages()
    }

    func invalidateCompactionIfBoundaryRemoved() {
        guard let boundaryID = manager?.conversation(id: conversationID)?.compactedUpToMessageID else { return }
        if !messages.contains(where: { $0.id == boundaryID }) {
            manager?.clearCompactedSummary(for: conversationID)
        }
    }

    public func rewriteMessage(_ id: UUID, action: AssistantRewriteAction) {
        guard !isStreaming,
              let manager,
              let index = messages.firstIndex(where: { $0.id == id }),
              case let .custom(providerId) = manager.effectiveSelection(for: conversationID),
              let config = manager.resolvedProviderConfig(for: conversationID, providerId: providerId)
        else { return }

        let originalText = messages[index].text
        guard !originalText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }

        let runToken = beginRunToken()
        isStreaming = true
        rewritingMessageID = id
        manager.markExecuting(conversationID, running: true)

        activeTask = Task { [weak self] in
            guard let self else { return }
            let apiKey = await manager.providerStore.apiKeyAsync(for: config.id)
            var rewritten = ""
            let emitter = BalancedEmitter(duration: 0.28, frequency: 16, adaptiveToLength: true) { @MainActor [weak self] chunk in
                guard let self, activeRunToken == runToken,
                      let idx = messages.firstIndex(where: { $0.id == id })
                else { return }
                rewritten += chunk
                messages[idx].text = rewritten
            }
            do {
                try Task.checkCancellation()
                let turn = try await remoteClient.streamCompletion(
                    config: config,
                    apiKey: apiKey,
                    systemPrompt: action.prompt,
                    messages: [.user(text: originalText)],
                    tools: [],
                    onReasoningDelta: nil,
                    onTextDelta: { delta in
                        await emitter.add(delta)
                    }
                )
                await emitter.flushAndWait()
                try Task.checkCancellation()
                guard activeRunToken == runToken else { return }
                let final = turn.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if let idx = messages.firstIndex(where: { $0.id == id }) {
                    var updated = messages[idx]
                    if !final.isEmpty, final != originalText {
                        let archived = AssistantReplyVersion(
                            text: originalText,
                            reasoning: updated.reasoning,
                            thinkingDuration: updated.thinkingDuration,
                            thinkingSignature: updated.thinkingSignature,
                            modelLabel: updated.modelLabel,
                            createdAt: updated.timestamp
                        )
                        var updatedVersions = updated.previousVersions
                        updatedVersions.insert(archived, at: 0)
                        updated.previousVersions = AssistantReplyVersion.normalized(updatedVersions)
                        updated.text = final
                        updated.timestamp = Date()
                    } else {
                        updated.text = originalText
                    }
                    messages[idx] = updated
                }
                persistMessages()
            } catch is CancellationError {
                await emitter.cancel()
                return
            } catch {
                await emitter.cancel()
                guard activeRunToken == runToken else { return }
                if let idx = messages.firstIndex(where: { $0.id == id }) {
                    messages[idx].text = originalText
                }
                persistMessages()
            }
            guard activeRunToken == runToken else { return }
            rewritingMessageID = nil
            finishStreamingState(expectedToken: runToken)
        }
    }

    public func stopGenerating() {
        let stopToken = beginRunToken()
        activeTask?.cancel()
        activeTask = nil
        approvalGate.denyPending()

        var updated = messages
        var modifiedTools = false
        for idx in updated.indices {
            if updated[idx].role == .toolCall, updated[idx].toolExecution?.isRunning == true {
                updated[idx].toolExecution?.status = .cancelled
                updated[idx].toolExecution?.isError = true
                if updated[idx].toolExecution?.output.isEmpty == true {
                    updated[idx].toolExecution?.output = String(localized: "Cancelled by user.", bundle: .module)
                }
                modifiedTools = true
            }
        }
        if modifiedTools {
            messages = updated
        }

        let partial = streamText.trimmingCharacters(in: .whitespacesAndNewlines)
        let partialReasoning = streamReasoning.trimmingCharacters(in: .whitespacesAndNewlines)
        let duration = finalizeThinkingDuration()

        if !partial.isEmpty {
            appendMessage(
                AssistantChatMessage(
                    role: .assistant,
                    text: partial,
                    reasoning: partialReasoning,
                    thinkingDuration: duration,
                    modelLabel: manager?.activeModelLabel(for: conversationID)
                )
            )
            appendMessage(AssistantChatMessage(role: .notice, text: String(localized: "Generation stopped.", bundle: .module)))
        } else if !partialReasoning.isEmpty {
            appendMessage(
                AssistantChatMessage(
                    role: .assistant,
                    text: ".",
                    reasoning: partialReasoning,
                    thinkingDuration: duration,
                    isPlaceholderText: true,
                    modelLabel: manager?.activeModelLabel(for: conversationID)
                )
            )
            appendMessage(AssistantChatMessage(role: .notice, text: String(localized: "Generation stopped.", bundle: .module)))
        } else {
            persistMessages()
        }
        rewritingMessageID = nil
        finishStreamingState(expectedToken: stopToken)
    }

    public func resetOnDeviceContext() {
        onDeviceSessionBox = nil
        onDeviceExchangeCount = 0
    }

    public func runCompressionStream(
        sourceTitle: String,
        sourceTranscript: String,
        config: AIProviderConfig,
        apiKey: String?
    ) {
        appendMessage(
            AssistantChatMessage(
                role: .notice,
                text: String(localized: "Compressed from \"\(sourceTitle)\"", bundle: .module)
            )
        )
        let runToken = beginRunToken()
        activeTask?.cancel()
        isStreaming = true
        streamText = ""
        streamReasoning = ""
        streamThinkingDuration = 0
        streamGeneratedImages = []
        thinkingStartInstant = nil
        manager?.markExecuting(conversationID, running: true)

        let systemPrompt = manager?.configuration.compressionSystemPrompt
            ?? AssistantConfiguration.default.compressionSystemPrompt

        let cid = conversationID
        activeTask = Task { [weak self] in
            await AssistantTaskContext.$conversationID.withValue(cid) {
                guard let self else { return }
                do {
                    try Task.checkCancellation()
                    let clipped = await Task.detached(priority: .userInitiated) {
                        ConversationContextBuilder.clipPreservingHeadAndTail(sourceTranscript, maxChars: 160_000, headRatio: 0.35)
                    }.value
                    let turn = try await self.streamWithBalancedEmitter(
                        config: config,
                        apiKey: apiKey,
                        systemPrompt: systemPrompt,
                        messages: [.user(text: "Please summarize and compress this conversation so we can continue seamlessly:\n\n\(clipped)")],
                        tools: []
                    )
                    try Task.checkCancellation()
                    guard self.activeRunToken == runToken else { return }
                    let finalText = turn.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    let finalReasoning = turn.reasoning.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !finalText.isEmpty {
                        self.appendMessage(
                            AssistantChatMessage(
                                role: .assistant,
                                text: finalText,
                                reasoning: finalReasoning,
                                thinkingDuration: self.finalizeThinkingDuration(),
                                modelLabel: config.model
                            )
                        )
                    }
                } catch is CancellationError {
                    return
                } catch {
                    guard self.activeRunToken == runToken else { return }
                    self.appendMessage(AssistantChatMessage(role: .error, text: error.localizedDescription))
                }
                self.finishStreamingState(expectedToken: runToken)
            }
        }
    }
}
