//
//  AssistantSession+Streaming.swift
//  AssistantKit
//
//  Inference pipeline, remote SSE streaming & retries, multi-round tool loop,
//  and on-device / Private Cloud Compute Apple FoundationModels execution.
//

import Foundation
#if canImport(FoundationModels)
    import FoundationModels
#endif

// MARK: - On-Device FoundationModels Session Holders

#if canImport(FoundationModels)
    @available(macOS 26.0, iOS 26.0, *)
    @MainActor
    private final class OnDeviceAssistantSessionHolder {
        var session: LanguageModelSession
        let toolFingerprint: [String]

        init(instructions: String, tools: [any FoundationModels.Tool], toolFingerprint: [String]) {
            self.toolFingerprint = toolFingerprint
            session = LanguageModelSession(
                model: SystemLanguageModel.default,
                tools: tools,
                instructions: instructions
            )
        }
    }

    #if compiler(>=6.4)
        @available(macOS 27.0, iOS 27.0, *)
        @MainActor
        private final class PrivateCloudComputeAssistantSessionHolder {
            var session: LanguageModelSession
            let toolFingerprint: [String]

            init(instructions: String, tools: [any FoundationModels.Tool], toolFingerprint: [String]) {
                self.toolFingerprint = toolFingerprint
                session = LanguageModelSession(
                    model: PrivateCloudComputeLanguageModel(),
                    tools: tools,
                    instructions: instructions
                )
            }
        }
    #endif
#endif

extension AssistantSession {
    // MARK: - Inference Pipeline

    func startInference() {
        guard let manager else { return }
        let selection = manager.effectiveSelection(for: conversationID)
        let cid = conversationID
        let runToken = beginRunToken()
        activeTask?.cancel()
        activeTask = Task { [weak self] in
            await AssistantTaskContext.$conversationID.withValue(cid) {
                guard let self else { return }
                switch selection {
                case .appleIntelligence:
                    await self.runAppleIntelligenceTurn(runToken: runToken)
                case .applePrivateCloudCompute:
                    await self.runPrivateCloudComputeTurn(runToken: runToken)
                case let .custom(providerId):
                    guard let config = manager.resolvedProviderConfig(for: cid, providerId: providerId) else {
                        self.appendMessage(
                            AssistantChatMessage(
                                role: .error,
                                text: String(localized: "Selected AI provider was not found. Choose one in AI Providers.", bundle: .module)
                            )
                        )
                        return
                    }
                    await self.runRemoteProviderLoop(config: config, runToken: runToken)
                }
            }
        }
    }

    func runRemoteProviderLoop(config: AIProviderConfig, runToken: UInt64) async {
        guard let manager else { return }
        isStreaming = true
        streamText = ""
        streamReasoning = ""
        streamThinkingDuration = 0
        streamGeneratedImages = []
        thinkingStartInstant = nil
        activeToolStatus = nil
        canContinueAfterToolLimit = false
        manager.markExecuting(conversationID, running: true)

        let apiKey = await manager.providerStore.apiKeyAsync(for: config.id)
        let toolSet = manager.makeToolSet(for: conversationID)
        let budget = manager.contextTokenBudget
        let maxRounds = manager.configuration.maxRemoteToolRounds
        var hasAutoCompactedThisTurn = false

        do {
            for round in 0 ..< maxRounds {
                try Task.checkCancellation()
                streamText = ""
                streamReasoning = ""
                streamThinkingDuration = 0
                streamGeneratedImages = []
                thinkingStartInstant = nil

                let baseSystem = manager.buildInstructions(for: conversationID, compactForOnDevice: false)
                var convMeta = manager.conversation(id: conversationID)
                let currentMessages = messages
                let toolSchemas = toolSet.schemas
                let initialSummary = convMeta?.compactedSummary
                let initialBoundary = convMeta?.compactedUpToMessageID
                var prepared = await Task.detached(priority: .userInitiated) {
                    ConversationContextBuilder.build(
                        messages: currentMessages,
                        baseSystemPrompt: baseSystem,
                        tools: toolSchemas,
                        tokenBudget: budget,
                        compactedSummary: initialSummary,
                        compactedUpToMessageID: initialBoundary
                    )
                }.value

                if !hasAutoCompactedThisTurn,
                   manager.autoCompactContextEnabled,
                   prepared.estimatedTokens >= Int(Double(budget) * 0.80) || prepared.didPrune
                {
                    hasAutoCompactedThisTurn = true
                    if await compactHistoryInPlace(config: config, apiKey: apiKey, announceNotice: true) {
                        convMeta = manager.conversation(id: conversationID)
                        let updatedMessages = messages
                        let updatedSummary = convMeta?.compactedSummary
                        let updatedBoundary = convMeta?.compactedUpToMessageID
                        prepared = await Task.detached(priority: .userInitiated) {
                            ConversationContextBuilder.build(
                                messages: updatedMessages,
                                baseSystemPrompt: baseSystem,
                                tools: toolSchemas,
                                tokenBudget: budget,
                                compactedSummary: updatedSummary,
                                compactedUpToMessageID: updatedBoundary
                            )
                        }.value
                    }
                }

                didPruneContext = prepared.didPrune
                lastEstimatedTokens = prepared.estimatedTokens

                let activeCaps = manager.activeModelCapabilities(for: conversationID)
                let wireTurns = Self.filterTurns(prepared.turns, for: activeCaps)

                let turn = try await streamCompletionWithRetry(
                    config: config,
                    apiKey: apiKey,
                    systemPrompt: prepared.systemPrompt,
                    messages: wireTurns,
                    tools: toolSet.schemas
                )

                let rawReplyText = turn.text.trimmingCharacters(in: .whitespacesAndNewlines)
                let replyText = resolveCitationsIfNeeded(rawReplyText)
                let replyReasoning = turn.reasoning.trimmingCharacters(in: .whitespacesAndNewlines)
                let thinkingDuration = finalizeThinkingDuration()
                let generatedPrefix = String(localized: "Generated Image", bundle: .module)
                let generatedAttachments: [AssistantAttachment]
                if !turn.generatedImages.isEmpty, streamGeneratedImages.count == turn.generatedImages.count {
                    generatedAttachments = Self.renumberedGeneratedAttachments(streamGeneratedImages, prefix: generatedPrefix)
                } else if !turn.generatedImages.isEmpty {
                    let rawImages = turn.generatedImages
                    generatedAttachments = await Task.detached(priority: .userInitiated) {
                        Self.makeImageAttachments(from: rawImages, defaultNamePrefix: generatedPrefix)
                    }.value
                } else {
                    generatedAttachments = []
                }

                if turn.toolCalls.isEmpty {
                    if !replyText.isEmpty || !replyReasoning.isEmpty || !generatedAttachments.isEmpty {
                        appendMessage(
                            AssistantChatMessage(
                                role: .assistant,
                                text: replyText.isEmpty ? "." : replyText,
                                reasoning: replyReasoning,
                                thinkingDuration: thinkingDuration,
                                thinkingSignature: turn.thinkingSignature,
                                isPlaceholderText: replyText.isEmpty,
                                attachments: generatedAttachments,
                                modelLabel: config.model,
                                tokenUsage: turn.usage,
                                previousVersions: replyText.isEmpty ? [] : consumeCarriedVersions()
                            )
                        )
                    }
                    if let reportedUsage = turn.usage {
                        lastTokenUsage = reportedUsage
                        if reportedUsage.promptTokens > 0 {
                            lastEstimatedTokens = reportedUsage.promptTokens
                        }
                    }
                    break
                }

                let turnGroupID = UUID()
                if !replyText.isEmpty || !replyReasoning.isEmpty || !generatedAttachments.isEmpty {
                    appendMessage(
                        AssistantChatMessage(
                            role: .assistant,
                            text: replyText.isEmpty ? "." : replyText,
                            reasoning: replyReasoning,
                            thinkingDuration: thinkingDuration,
                            thinkingSignature: turn.thinkingSignature,
                            isPlaceholderText: replyText.isEmpty,
                            turnGroupID: turnGroupID,
                            attachments: generatedAttachments,
                            modelLabel: config.model,
                            tokenUsage: turn.usage
                        )
                    )
                }
                if let reportedUsage = turn.usage {
                    lastTokenUsage = reportedUsage
                }
                streamText = ""
                streamReasoning = ""
                streamThinkingDuration = 0
                streamGeneratedImages = []

                var requestedAgentUpgrade = false
                for call in turn.toolCalls {
                    try Task.checkCancellation()
                    if call.name.lowercased() == "request_agent_mode" {
                        let resolved = toolSet.resolve(call)
                        let args = (resolved?.arguments ?? AssistantToolArguments(json: call.argumentsJSON)).decodedJSONValue()
                        pendingAgentModeReason = args["reason"]?.string
                            ?? resolved?.reason
                            ?? String(localized: "This request needs Agent mode tools or live state inspection.", bundle: .module)
                        requestedAgentUpgrade = true
                        break
                    }
                    await executeToolCall(call, using: toolSet, turnGroupID: turnGroupID)
                    try Task.checkCancellation()
                }
                try Task.checkCancellation()
                guard activeRunToken == runToken else { return }
                activeToolStatus = nil
                if requestedAgentUpgrade { break }

                if round == maxRounds - 1 {
                    streamText = ""
                    streamReasoning = ""
                    streamThinkingDuration = 0
                    thinkingStartInstant = nil
                    let wrapBase = manager.buildInstructions(for: conversationID, compactForOnDevice: false)
                    let wrapMeta = manager.conversation(id: conversationID)
                    let wrapMessages = messages
                    let wrapSummary = wrapMeta?.compactedSummary
                    let wrapBoundary = wrapMeta?.compactedUpToMessageID
                    let wrapPrepared = await Task.detached(priority: .userInitiated) {
                        ConversationContextBuilder.build(
                            messages: wrapMessages,
                            baseSystemPrompt: wrapBase,
                            tools: [],
                            tokenBudget: budget,
                            compactedSummary: wrapSummary,
                            compactedUpToMessageID: wrapBoundary
                        )
                    }.value
                    let wrapCaps = manager.activeModelCapabilities(for: conversationID)
                    let wrapTurns = Self.filterTurns(wrapPrepared.turns, for: wrapCaps)
                    if let summaryTurn = try? await streamCompletionWithRetry(
                        config: config,
                        apiKey: apiKey,
                        systemPrompt: wrapPrepared.systemPrompt,
                        messages: wrapTurns,
                        tools: []
                    ) {
                        let summaryText = resolveCitationsIfNeeded(
                            summaryTurn.text.trimmingCharacters(in: .whitespacesAndNewlines)
                        )
                        let summaryReasoning = summaryTurn.reasoning.trimmingCharacters(in: .whitespacesAndNewlines)
                        let summaryPrefix = String(localized: "Generated Image", bundle: .module)
                        let summaryAttachments: [AssistantAttachment]
                        if !summaryTurn.generatedImages.isEmpty, streamGeneratedImages.count == summaryTurn.generatedImages.count {
                            summaryAttachments = Self.renumberedGeneratedAttachments(streamGeneratedImages, prefix: summaryPrefix)
                        } else if !summaryTurn.generatedImages.isEmpty {
                            let rawImages = summaryTurn.generatedImages
                            summaryAttachments = await Task.detached(priority: .userInitiated) {
                                Self.makeImageAttachments(from: rawImages, defaultNamePrefix: summaryPrefix)
                            }.value
                        } else {
                            summaryAttachments = []
                        }
                        if !summaryText.isEmpty || !summaryReasoning.isEmpty || !summaryAttachments.isEmpty {
                            appendMessage(
                                AssistantChatMessage(
                                    role: .assistant,
                                    text: summaryText.isEmpty ? "." : summaryText,
                                    reasoning: summaryReasoning,
                                    thinkingDuration: finalizeThinkingDuration(),
                                    isPlaceholderText: summaryText.isEmpty,
                                    attachments: summaryAttachments,
                                    modelLabel: config.model
                                )
                            )
                        }
                    }
                    canContinueAfterToolLimit = true
                    appendMessage(
                        AssistantChatMessage(
                            role: .notice,
                            text: String(localized: "Stopped after \(maxRounds) tool rounds. Continue to keep going.", bundle: .module)
                        )
                    )
                }
            }

            guard activeRunToken == runToken else { return }
            finishStreamingState(expectedToken: runToken)
            schedulePostActions(using: config, apiKey: apiKey)
        } catch is CancellationError {
            return
        } catch {
            guard activeRunToken == runToken else { return }
            preservePartialStreamIfNeeded(modelLabel: config.model)
            appendMessage(AssistantChatMessage(role: .error, text: error.localizedDescription))
            finishStreamingState(expectedToken: runToken)
        }
    }

    // MARK: - Live Tool Execution

    @discardableResult
    func executeToolCall(
        _ call: LLMToolCall,
        using toolSet: AssistantToolSet,
        turnGroupID: UUID
    ) async -> String {
        guard let resolved = toolSet.resolve(call) else {
            let unknownOutput = "No tool named \(call.name) is available. Call one of the provided tools instead."
            let execution = AssistantToolExecution(
                callID: call.id,
                toolName: call.name,
                argumentsJSON: call.argumentsJSON,
                rawArgumentsJSON: call.argumentsJSON,
                reason: AssistantToolReason.reason(in: call.argumentsJSON),
                output: unknownOutput,
                isError: true,
                status: .failed,
                targets: [],
                durationMs: 0,
                turnGroupID: turnGroupID,
                extraFields: call.extraFields
            )
            appendMessage(AssistantChatMessage(
                role: .toolCall,
                text: call.name,
                turnGroupID: turnGroupID,
                toolExecution: execution
            ))
            return unknownOutput
        }

        let tool = resolved.tool
        let targets = tool.targets(from: resolved.arguments)
        let rowID = UUID()

        let runningExec = AssistantToolExecution(
            callID: call.id,
            toolName: tool.functionName,
            argumentsJSON: resolved.arguments.json,
            rawArgumentsJSON: resolved.rawArgumentsJSON,
            reason: resolved.reason,
            output: "",
            isError: false,
            status: .running,
            targets: targets,
            durationMs: 0,
            turnGroupID: turnGroupID,
            extraFields: call.extraFields
        )
        appendMessage(AssistantChatMessage(
            id: rowID,
            role: .toolCall,
            text: tool.displayName,
            turnGroupID: turnGroupID,
            toolExecution: runningExec
        ))
        activeToolStatus = resolved.reason ?? tool.activeStatusText

        let start = ContinuousClock.now
        let clientName = manager?.configuration.defaultClientName ?? AssistantConfiguration.default.defaultClientName
        let context = AssistantToolContext(
            conversationID: conversationID,
            clientName: clientName,
            reason: resolved.reason,
            argumentOrder: resolved.argumentOrder,
            rawArgumentsJSON: resolved.rawArgumentsJSON,
            approvalGate: approvalGate
        )

        do {
            let output = try await tool.execute(resolved.arguments, context: context)
            let elapsed = elapsedMilliseconds(since: start)
            let wasDenied = output.isError && output.text.localizedCaseInsensitiveContains("declined by the user")
            let status: AssistantToolExecutionStatus = wasDenied ? .denied : (output.isError ? .failed : .succeeded)
            let finalText = wasDenied
                ? "The user denied this call. Do not retry it unless the user asks you to."
                : output.modelText
            if !output.references.isEmpty {
                registerReferenceURLs(output.references)
            }
            let toolAttachments: [AssistantAttachment]
            if output.images.isEmpty, output.audio.isEmpty {
                toolAttachments = []
            } else {
                let rawImages = output.images
                let rawAudio = output.audio
                let toolDisplayName = tool.displayName
                toolAttachments = await Task.detached(priority: .userInitiated) {
                    Self.makeToolOutputAttachments(images: rawImages, audio: rawAudio, toolName: toolDisplayName)
                }.value
            }
            settleToolRow(
                rowID: rowID,
                output: finalText,
                isError: output.isError,
                status: status,
                targets: output.targets.isEmpty ? targets : output.targets,
                durationMs: elapsed,
                attachments: toolAttachments
            )
            return finalText
        } catch AssistantToolError.denied {
            let deniedText = "The user denied this call. Do not retry it unless the user asks you to."
            settleToolRow(
                rowID: rowID,
                output: deniedText,
                isError: true,
                status: .denied,
                targets: targets,
                durationMs: elapsedMilliseconds(since: start)
            )
            return deniedText
        } catch is CancellationError {
            let cancelText = String(localized: "Cancelled by user.", bundle: .module)
            settleToolRow(
                rowID: rowID,
                output: cancelText,
                isError: true,
                status: .cancelled,
                targets: targets,
                durationMs: elapsedMilliseconds(since: start)
            )
            return cancelText
        } catch {
            let failText = "Tool execution failed. Reason: \(error.localizedDescription)"
            settleToolRow(
                rowID: rowID,
                output: failText,
                isError: true,
                status: .failed,
                targets: targets,
                durationMs: elapsedMilliseconds(since: start)
            )
            return failText
        }
    }

    func settleToolRow(
        rowID: UUID,
        output: String,
        isError: Bool,
        status: AssistantToolExecutionStatus,
        targets: [String],
        durationMs: Int,
        attachments: [AssistantAttachment] = []
    ) {
        guard let idx = messages.firstIndex(where: { $0.id == rowID }) else { return }
        var updated = messages[idx]
        updated.toolExecution?.output = output
        updated.toolExecution?.isError = isError
        updated.toolExecution?.status = status
        updated.toolExecution?.targets = targets
        updated.toolExecution?.durationMs = durationMs
        if !attachments.isEmpty {
            updated.attachments = attachments
        }
        messages[idx] = updated
        persistMessages()
    }

    // MARK: - Streaming with Retry & BalancedEmitter

    func streamCompletionWithRetry(
        config: AIProviderConfig,
        apiKey: String?,
        systemPrompt: String,
        messages: [LLMConversationTurn],
        tools: [LLMToolSchema]
    ) async throws -> LLMResponseTurn {
        let maxRetries = 2
        var attempt = 0
        while true {
            try Task.checkCancellation()
            do {
                let turn = try await streamWithBalancedEmitter(
                    config: config,
                    apiKey: apiKey,
                    systemPrompt: systemPrompt,
                    messages: messages,
                    tools: tools
                )
                activeToolStatus = nil
                return turn
            } catch {
                let receivedAnyOutput = !streamText.isEmpty || !streamReasoning.isEmpty
                guard attempt < maxRetries,
                      !receivedAnyOutput,
                      RemoteLLMClient.isRetryableError(error)
                else {
                    throw error
                }
                attempt += 1
                activeToolStatus = String(localized: "Connection interrupted, retrying (\(attempt)/\(maxRetries))…", bundle: .module)
                let delaySeconds: Double = attempt == 1 ? 1.5 : 3.5
                try await Task.sleep(nanoseconds: UInt64(delaySeconds * 1_000_000_000))
            }
        }
    }

    func streamWithBalancedEmitter(
        config: AIProviderConfig,
        apiKey: String?,
        systemPrompt: String,
        messages: [LLMConversationTurn],
        tools: [LLMToolSchema]
    ) async throws -> LLMResponseTurn {
        liveStreamStartDate = Date()

        let reasoningEmitter = BalancedEmitter(duration: 0.24, frequency: 16, adaptiveToLength: true) { @MainActor [weak self] chunk in
            guard let self, isStreaming else { return }
            recordStreamProgress()
            if thinkingStartInstant == nil {
                thinkingStartInstant = .now
            }
            streamReasoning += chunk
            updateThinkingDuration(wholeSecondsOnly: true)
        }

        let textEmitter = BalancedEmitter(duration: 0.28, frequency: 20, adaptiveToLength: true) { @MainActor [weak self] chunk in
            guard let self, isStreaming else { return }
            recordStreamProgress()
            if thinkingStartInstant != nil {
                _ = finalizeThinkingDuration()
            }
            streamText += chunk
        }

        let reasoningFlushGate = ReasoningFlushGate()
        armStreamSilenceTimer()
        defer { cancelStreamSilenceTimer() }

        do {
            let turn: LLMResponseTurn
            if let backendID = config.customBackendID {
                guard let customBackend = manager?.backend(id: backendID) else {
                    throw RemoteLLMError.decodingError(
                        String(localized: "Custom inference backend '\(backendID)' is not registered.", bundle: .module)
                    )
                }
                let capabilities = manager?.activeModelCapabilities(for: conversationID)
                    ?? customBackend.capabilities(for: config.model)
                let request = AssistantLLMBackendRequest(
                    providerConfig: config,
                    model: config.model,
                    systemPrompt: systemPrompt,
                    messages: messages,
                    tools: tools,
                    maxTokens: config.maxOutputTokens,
                    temperature: config.temperature,
                    additionalBodyFields: config.additionalBodyFields,
                    capabilities: capabilities
                )
                let accumulator = BackendStreamAccumulator()
                try await customBackend.streamCompletion(request: request) { event in
                    switch event {
                    case let .reasoningDelta(delta):
                        accumulator.appendReasoning(delta)
                        reasoningFlushGate.markPending()
                        await reasoningEmitter.add(delta)
                    case let .textDelta(delta):
                        accumulator.appendText(delta)
                        if reasoningFlushGate.consumePending() {
                            await reasoningEmitter.flushAndWait()
                        }
                        await textEmitter.add(delta)
                    case let .toolCall(call):
                        accumulator.appendToolCall(call)
                    case let .imageGenerated(image):
                        accumulator.appendImage(image)
                        let liveAtts = Self.makeImageAttachments(
                            from: [image],
                            defaultNamePrefix: String(localized: "Generated Image", bundle: .module)
                        )
                        await MainActor.run { [weak self] in
                            guard let self, isStreaming else { return }
                            recordStreamProgress()
                            streamGeneratedImages.append(contentsOf: liveAtts)
                        }
                    case let .thinkingSignature(sig):
                        accumulator.appendSignature(sig)
                    case let .usage(usage):
                        accumulator.setUsage(usage)
                    }
                }
                turn = accumulator.buildResponseTurn()
            } else {
                turn = try await remoteClient.streamCompletion(
                    config: config,
                    apiKey: apiKey,
                    systemPrompt: systemPrompt,
                    messages: messages,
                    tools: tools,
                    onReasoningDelta: { delta in
                        reasoningFlushGate.markPending()
                        await reasoningEmitter.add(delta)
                    },
                    onImageGenerated: { image in
                        let liveAtts = Self.makeImageAttachments(
                            from: [image],
                            defaultNamePrefix: String(localized: "Generated Image", bundle: .module)
                        )
                        await MainActor.run { [weak self] in
                            guard let self, isStreaming else { return }
                            recordStreamProgress()
                            streamGeneratedImages.append(contentsOf: liveAtts)
                        }
                    },
                    onTextDelta: { delta in
                        if reasoningFlushGate.consumePending() {
                            await reasoningEmitter.flushAndWait()
                        }
                        await textEmitter.add(delta)
                    }
                )
            }
            if reasoningFlushGate.consumePending() {
                await reasoningEmitter.flushAndWait()
            }
            await textEmitter.flushAndWait()
            return turn
        } catch {
            await reasoningEmitter.cancel()
            await textEmitter.cancel()
            throw error
        }
    }

    func recordStreamProgress() {
        lastStreamProgressInstant = .now
        if activeToolStatus != nil {
            activeToolStatus = nil
        }
        if streamSilenceTask == nil {
            armStreamSilenceTimer()
        }
    }

    func armStreamSilenceTimer() {
        lastStreamProgressInstant = .now
        guard streamSilenceTask == nil else { return }
        // Single looping watchdog task per stream (replaces per-chunk Task cancel/spawn churn).
        streamSilenceTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self, isStreaming else { break }
                let elapsed = lastStreamProgressInstant.duration(to: .now)
                if elapsed < Self.streamSilenceDelay {
                    let remaining = Self.streamSilenceDelay - elapsed
                    try? await Task.sleep(for: remaining)
                    continue
                }
                if activeToolStatus == nil, !approvalGate.hasPendingRequest {
                    activeToolStatus = String(localized: "Waiting for response…", bundle: .module)
                }
                try? await Task.sleep(for: Self.streamSilenceDelay)
            }
            self?.streamSilenceTask = nil
        }
    }

    func cancelStreamSilenceTimer() {
        streamSilenceTask?.cancel()
        streamSilenceTask = nil
    }

    func updateThinkingDuration(wholeSecondsOnly: Bool = false) {
        guard let start = thinkingStartInstant else { return }
        let elapsed = start.duration(to: .now)
        let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
        if wholeSecondsOnly {
            let whole = floor(seconds)
            if whole > floor(streamThinkingDuration) {
                streamThinkingDuration = whole
            }
        } else {
            streamThinkingDuration = seconds
        }
    }

    func finalizeThinkingDuration() -> TimeInterval {
        updateThinkingDuration(wholeSecondsOnly: false)
        let result = streamThinkingDuration
        thinkingStartInstant = nil
        return result
    }

    func preservePartialStreamIfNeeded(modelLabel: String?) {
        let partialText = streamText.trimmingCharacters(in: .whitespacesAndNewlines)
        let partialReasoning = streamReasoning.trimmingCharacters(in: .whitespacesAndNewlines)
        let duration = finalizeThinkingDuration()
        guard !partialText.isEmpty || !partialReasoning.isEmpty else { return }
        appendMessage(
            AssistantChatMessage(
                role: .assistant,
                text: partialText.isEmpty ? "." : partialText,
                reasoning: partialReasoning,
                thinkingDuration: duration,
                isPlaceholderText: partialText.isEmpty,
                modelLabel: modelLabel
            )
        )
        streamText = ""
        streamReasoning = ""
        streamThinkingDuration = 0
    }

    func elapsedMilliseconds(since start: ContinuousClock.Instant) -> Int {
        let elapsed = start.duration(to: .now)
        return Int(elapsed.components.seconds * 1000) + Int(elapsed.components.attoseconds / 1_000_000_000_000_000)
    }

    // MARK: - On-Device Apple Intelligence (macOS 26+ / iOS 26+)

    #if canImport(FoundationModels)
        @available(macOS 26.0, iOS 26.0, *)
        func resolveBridgedFoundationModelsTools(
            manager: AssistantManager,
            toolSet: AssistantToolSet
        ) -> (tools: [any FoundationModels.Tool], fingerprint: [String]) {
            let nativeTools = manager.resolveOnDeviceTools(for: conversationID)
            let nativeNames = Set(nativeTools.map { $0.name.lowercased() })
            let bridged = AssistantFoundationModelsToolProxy.makeProxies(
                from: toolSet,
                excludingNames: nativeNames
            ) { [weak self] call in
                try await MainActor.run {
                    guard let self else { throw CancellationError() }
                    if call.name.lowercased() == "request_agent_mode" {
                        let resolved = toolSet.resolve(call)
                        let args = (resolved?.arguments ?? AssistantToolArguments(json: call.argumentsJSON)).decodedJSONValue()
                        let reason = args["reason"]?.string
                            ?? resolved?.reason
                            ?? String(localized: "This request needs Agent mode tools or live state inspection.", bundle: .module)
                        self.pendingAgentModeReason = reason
                        throw AssistantFoundationModelsBridgeError.agentModeUpgradeRequested(reason: reason)
                    }
                    return ()
                }
                guard let self else { throw CancellationError() }
                let turnGroupID = UUID()
                let output = await executeToolCall(call, using: toolSet, turnGroupID: turnGroupID)
                await MainActor.run {
                    self.activeToolStatus = nil
                }
                return output
            }
            let combined = nativeTools + bridged
            let fingerprint = combined.map(\.name).sorted()
            return (combined, fingerprint)
        }

        @available(macOS 26.0, iOS 26.0, *)
        static func isAgentModeUpgradeError(_ error: Error) -> Bool {
            if error is AssistantFoundationModelsBridgeError {
                return true
            }
            if let toolCallError = error as? LanguageModelSession.ToolCallError,
               toolCallError.underlyingError is AssistantFoundationModelsBridgeError
            {
                return true
            }
            return false
        }
    #endif

    func runAppleIntelligenceTurn(runToken: UInt64) async {
        guard let manager else { return }
        #if canImport(FoundationModels)
            if #available(macOS 26.0, iOS 26.0, *) {
                let status = await AppleIntelligenceStatus.refresh()
                guard status == .available else {
                    appendMessage(AssistantChatMessage(role: .error, text: status.localizedDescription))
                    return
                }
                guard let prompt = messages.last(where: { $0.role == .user })?.text else { return }

                isStreaming = true
                liveStreamStartDate = Date()
                streamText = ""
                streamReasoning = ""
                manager.markExecuting(conversationID, running: true)

                if onDeviceExchangeCount >= 8 {
                    onDeviceSessionBox = nil
                    onDeviceExchangeCount = 0
                    appendMessage(
                        AssistantChatMessage(
                            role: .notice,
                            text: String(localized: "On-device context refreshed with recent summary.", bundle: .module)
                        )
                    )
                }

                let toolSet = manager.makeToolSet(for: conversationID)
                let resolvedTools = resolveBridgedFoundationModelsTools(manager: manager, toolSet: toolSet)

                do {
                    let holder: OnDeviceAssistantSessionHolder
                    if let existing = onDeviceSessionBox as? OnDeviceAssistantSessionHolder,
                       existing.toolFingerprint == resolvedTools.fingerprint
                    {
                        holder = existing
                    } else {
                        var instructions = manager.buildInstructions(for: conversationID, compactForOnDevice: true)
                        let prior = Array(messages.dropLast())
                        let digest = await Task.detached(priority: .userInitiated) {
                            ConversationContextBuilder.buildOnDeviceHistoryDigest(from: prior)
                        }.value
                        if !digest.isEmpty {
                            instructions += "\n\n" + digest
                        }
                        holder = OnDeviceAssistantSessionHolder(
                            instructions: instructions,
                            tools: resolvedTools.tools,
                            toolFingerprint: resolvedTools.fingerprint
                        )
                        onDeviceSessionBox = holder
                    }

                    var latestContent = ""
                    var lastPublish: ContinuousClock.Instant = .now - .milliseconds(100)
                    for try await snapshot in holder.session.streamResponse(to: prompt) {
                        try Task.checkCancellation()
                        latestContent = snapshot.content
                        if lastPublish.duration(to: .now) >= .milliseconds(60) {
                            streamText = latestContent
                            lastPublish = .now
                        }
                    }
                    if streamText != latestContent {
                        streamText = latestContent
                    }
                    let finalText = resolveCitationsIfNeeded(streamText.trimmingCharacters(in: .whitespacesAndNewlines))
                    appendMessage(
                        AssistantChatMessage(
                            role: .assistant,
                            text: finalText.isEmpty ? String(localized: "(No response)", bundle: .module) : finalText,
                            modelLabel: String(localized: "Apple Intelligence", bundle: .module),
                            previousVersions: finalText.isEmpty ? [] : consumeCarriedVersions()
                        )
                    )
                    onDeviceExchangeCount += 1
                } catch is CancellationError {
                    return
                } catch where Self.isAgentModeUpgradeError(error) {
                    onDeviceSessionBox = nil
                } catch {
                    guard activeRunToken == runToken else { return }
                    preservePartialStreamIfNeeded(modelLabel: String(localized: "Apple Intelligence", bundle: .module))
                    appendMessage(AssistantChatMessage(role: .error, text: error.localizedDescription))
                }

                finishStreamingState(expectedToken: runToken)
                return
            }
        #endif
        appendMessage(AssistantChatMessage(role: .error, text: AppleIntelligenceStatus.current.localizedDescription))
    }

    // MARK: - Apple Intelligence Private Cloud Compute (macOS 27+ / iOS 27+)

    func runPrivateCloudComputeTurn(runToken: UInt64) async {
        guard let manager else { return }
        #if canImport(FoundationModels) && compiler(>=6.4)
            if #available(macOS 27.0, iOS 27.0, *) {
                let status = await ApplePrivateCloudComputeStatus.refresh()
                guard status == .available else {
                    appendMessage(AssistantChatMessage(role: .error, text: status.localizedDescription))
                    return
                }
                guard let prompt = messages.last(where: { $0.role == .user })?.text else { return }

                isStreaming = true
                liveStreamStartDate = Date()
                streamText = ""
                streamReasoning = ""
                manager.markExecuting(conversationID, running: true)

                let toolSet = manager.makeToolSet(for: conversationID)
                let resolvedTools = resolveBridgedFoundationModelsTools(manager: manager, toolSet: toolSet)

                do {
                    let holder: PrivateCloudComputeAssistantSessionHolder
                    if let existing = onDeviceSessionBox as? PrivateCloudComputeAssistantSessionHolder,
                       existing.toolFingerprint == resolvedTools.fingerprint
                    {
                        holder = existing
                    } else {
                        var instructions = manager.buildInstructions(for: conversationID, compactForOnDevice: false)
                        let prior = Array(messages.dropLast())
                        let digest = await Task.detached(priority: .userInitiated) {
                            ConversationContextBuilder.buildOnDeviceHistoryDigest(from: prior)
                        }.value
                        if !digest.isEmpty {
                            instructions += "\n\n" + digest
                        }
                        holder = PrivateCloudComputeAssistantSessionHolder(
                            instructions: instructions,
                            tools: resolvedTools.tools,
                            toolFingerprint: resolvedTools.fingerprint
                        )
                        onDeviceSessionBox = holder
                    }

                    var latestContent = ""
                    var lastPublish: ContinuousClock.Instant = .now - .milliseconds(100)
                    for try await snapshot in holder.session.streamResponse(to: prompt) {
                        try Task.checkCancellation()
                        latestContent = snapshot.content
                        if lastPublish.duration(to: .now) >= .milliseconds(60) {
                            streamText = latestContent
                            lastPublish = .now
                        }
                    }
                    if streamText != latestContent {
                        streamText = latestContent
                    }
                    let finalText = resolveCitationsIfNeeded(streamText.trimmingCharacters(in: .whitespacesAndNewlines))
                    appendMessage(
                        AssistantChatMessage(
                            role: .assistant,
                            text: finalText.isEmpty ? String(localized: "(No response)", bundle: .module) : finalText,
                            modelLabel: String(localized: "Apple Intelligence (PCC)", bundle: .module),
                            previousVersions: finalText.isEmpty ? [] : consumeCarriedVersions()
                        )
                    )
                } catch is CancellationError {
                    return
                } catch where Self.isAgentModeUpgradeError(error) {
                    onDeviceSessionBox = nil
                } catch let pccError as PrivateCloudComputeLanguageModel.Error {
                    guard activeRunToken == runToken else { return }
                    preservePartialStreamIfNeeded(modelLabel: String(localized: "Apple Intelligence (PCC)", bundle: .module))
                    let friendly: String = switch pccError {
                    case .networkFailure:
                        String(localized: "Unable to reach Apple Private Cloud Compute. Check your network connection and retry.", bundle: .module)
                    case .quotaLimitReached:
                        String(localized: "Apple Private Cloud Compute usage limit reached. Try again later or switch to On-Device / another provider.", bundle: .module)
                    case .serviceUnavailable:
                        String(localized: "Apple Private Cloud Compute is temporarily unavailable. Try again in a moment.", bundle: .module)
                    @unknown default:
                        pccError.localizedDescription
                    }
                    appendMessage(AssistantChatMessage(role: .error, text: friendly))
                } catch {
                    guard activeRunToken == runToken else { return }
                    preservePartialStreamIfNeeded(modelLabel: String(localized: "Apple Intelligence (PCC)", bundle: .module))
                    appendMessage(AssistantChatMessage(role: .error, text: error.localizedDescription))
                }

                finishStreamingState(expectedToken: runToken)
                return
            }
        #endif
        appendMessage(AssistantChatMessage(role: .error, text: ApplePrivateCloudComputeStatus.current.localizedDescription))
    }
}

private final class ReasoningFlushGate: @unchecked Sendable {
    private let lock = NSLock()
    var pending = false

    func markPending() {
        lock.lock()
        pending = true
        lock.unlock()
    }

    func consumePending() -> Bool {
        lock.lock()
        let wasPending = pending
        pending = false
        lock.unlock()
        return wasPending
    }
}

private final class BackendStreamAccumulator: @unchecked Sendable {
    private let lock = NSLock()
    var fullText = ""
    var fullReasoning = ""
    var toolCalls: [LLMToolCall] = []
    var generatedImages: [LLMImageAttachment] = []
    var thinkingSignature = ""
    var usage: LLMTokenUsage?

    func appendReasoning(_ delta: String) {
        lock.lock()
        fullReasoning += delta
        lock.unlock()
    }

    func appendText(_ delta: String) {
        lock.lock()
        fullText += delta
        lock.unlock()
    }

    func appendToolCall(_ call: LLMToolCall) {
        lock.lock()
        toolCalls.append(call)
        lock.unlock()
    }

    func appendImage(_ image: LLMImageAttachment) {
        lock.lock()
        generatedImages.append(image)
        lock.unlock()
    }

    func appendSignature(_ sig: String) {
        lock.lock()
        thinkingSignature += sig
        lock.unlock()
    }

    func setUsage(_ usage: LLMTokenUsage) {
        lock.lock()
        self.usage = usage
        lock.unlock()
    }

    func buildResponseTurn() -> LLMResponseTurn {
        lock.lock()
        defer { lock.unlock() }
        return LLMResponseTurn(
            text: fullText,
            reasoning: fullReasoning,
            toolCalls: toolCalls,
            thinkingSignature: thinkingSignature.isEmpty ? nil : thinkingSignature,
            usage: usage,
            generatedImages: generatedImages
        )
    }
}
