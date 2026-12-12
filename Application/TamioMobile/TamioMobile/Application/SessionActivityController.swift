//
//  SessionActivityController.swift
//  TamioMobile
//
//  Maintains a single Live Activity reflecting active AI Assistant runs
//  (thinking, tool/SSH execution, pending approval, streaming reply) and open
//  SSH / Ghost Remote terminal sessions with live telemetry. When an AI run
//  finishes, it either hands the Dynamic Island seamlessly back to active SSH
//  sessions or shows a brief completion summary before dismissing.
//

import ActivityKit
import Combine
import Foundation
import MachineStatusView
import Observation
import TamioAssistant
import TamioModule
import UIKit

@MainActor
final class SessionActivityController {
    static let shared = SessionActivityController()

    private static let shellToolNames: Set<String> = [
        "run_command",
        "start_command",
        "run_snippet",
    ]

    private var activity: Activity<TamioSessionAttributes>?
    private var lastState: TamioSessionAttributes.ContentState?
    private var lastUpdateAt: Date = .distantPast
    private var lastTelemetryMachineID: RDMachine.ID?
    private var telemetryCancellables = Set<AnyCancellable>()

    // AI Assistant tracking
    private var aiRunStartedAt: [UUID: Date] = [:]
    private var lastPrimaryAIConversationID: UUID?
    private var aiObservationGeneration: UInt64 = 0
    private var aiObservationResyncTask: Task<Void, Never>?

    private init() {
        activity = Activity<TamioSessionAttributes>.activities.first(where: { $0.activityState == .active })
    }

    func sync() {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            endAll()
            return
        }

        let sshSessions = TerminalManager.shared.terminals.filter { !$0.closed }
        let remoteSessions = GhostRemoteSessionManager.shared.sessions.filter { $0.state == .connected }
        let terminalTotal = sshSessions.count + remoteSessions.count

        let assistant = ServerAssistant.shared
        let executingIDs = assistant.executingConversationIDs
        let approvalIDs = assistant.pendingApprovalConversationIDs
        let activeAIIDs = executingIDs.union(approvalIDs)

        pruneAIStartTimes(keeping: activeAIIDs)

        // Prioritize active AI runs (especially pending approvals) on the Dynamic Island.
        if !activeAIIDs.isEmpty,
           let primaryAIID = pickPrimaryAIConversation(
               activeIDs: activeAIIDs,
               approvalIDs: approvalIDs,
               assistant: assistant
           )
        {
            if aiRunStartedAt[primaryAIID] == nil {
                aiRunStartedAt[primaryAIID] = Date()
            }
            lastPrimaryAIConversationID = primaryAIID

            observeTelemetry(for: nil)
            let state = makeAIState(
                for: primaryAIID,
                activeAICount: activeAIIDs.count,
                backgroundSessionCount: terminalTotal,
                assistant: assistant
            )
            apply(state: state)
            scheduleAIObservation(for: activeAIIDs, primaryID: primaryAIID, assistant: assistant)
            return
        }

        stopAIObservation()

        guard terminalTotal > 0 else {
            if let previousAI = lastState, previousAI.mode == .aiAssistant {
                finishAIActivity(previousState: previousAI, assistant: assistant)
            } else {
                endAll()
            }
            return
        }

        lastPrimaryAIConversationID = nil

        let state: TamioSessionAttributes.ContentState
        let telemetryMachineID: RDMachine.ID?
        if let activeID = TerminalManager.shared.activeTerminalID,
           let active = sshSessions.first(where: { $0.id == activeID })
        {
            state = makeSSHState(for: active, total: terminalTotal)
            telemetryMachineID = active.machine.isNotPlaceholder() ? active.machine.id : nil
        } else if let firstSSH = sshSessions.first {
            state = makeSSHState(for: firstSSH, total: terminalTotal)
            telemetryMachineID = firstSSH.machine.isNotPlaceholder() ? firstSSH.machine.id : nil
        } else if let firstRemote = remoteSessions.first {
            state = .init(
                mode: .ghostRemote,
                activeCount: terminalTotal,
                primaryHost: firstRemote.hostName,
                countryFlag: "",
                endpoint: "\(firstRemote.host.address):\(firstRemote.host.port)",
                detail: terminalTotal == 1
                    ? String(localized: "Ghost Remote")
                    : String(localized: "\(terminalTotal) active sessions"),
                primarySessionID: firstRemote.id.uuidString,
                isGhostRemote: true
            )
            telemetryMachineID = nil
        } else {
            endAll()
            return
        }

        observeTelemetry(for: telemetryMachineID)
        apply(state: state)
    }

    // MARK: - Activity Lifecycle

    private func apply(state: TamioSessionAttributes.ContentState) {
        if let current = activeActivity() {
            guard lastState != state else { return }

            let majorChange = lastState?.mode != state.mode
                || lastState?.primarySessionID != state.primarySessionID
                || lastState?.activeCount != state.activeCount
                || lastState?.isGhostRemote != state.isGhostRemote
                || lastState?.aiPhase != state.aiPhase
                || lastState?.aiStepCount != state.aiStepCount
                || lastState?.aiCommandPreview != state.aiCommandPreview

            let now = Date()
            let minInterval: TimeInterval = state.mode == .aiAssistant ? 1.5 : 3.0
            if !majorChange, now.timeIntervalSince(lastUpdateAt) < minInterval {
                return
            }

            let alert = makeApprovalAlertIfNeeded(previous: lastState, next: state)
            lastState = state
            lastUpdateAt = now

            let content = ActivityContent(state: state, staleDate: Date().addingTimeInterval(3600))
            nonisolated(unsafe) let target = current
            Task {
                if let alert {
                    await target.update(content, alertConfiguration: alert)
                } else {
                    await target.update(content)
                }
            }
        } else {
            // ActivityKit rejects starting a new Live Activity while in the background.
            guard UIApplication.shared.applicationState != .background else { return }
            let attributes = TamioSessionAttributes(startedAt: state.aiStartedAt ?? Date())
            let content = ActivityContent(state: state, staleDate: Date().addingTimeInterval(3600))
            do {
                activity = try Activity.request(attributes: attributes, content: content, pushType: nil)
                lastState = state
                lastUpdateAt = Date()
            } catch {
                debugPrint("Live Activity request failed:", error.localizedDescription)
            }
        }
    }

    private func makeApprovalAlertIfNeeded(
        previous: TamioSessionAttributes.ContentState?,
        next: TamioSessionAttributes.ContentState
    ) -> AlertConfiguration? {
        guard next.mode == .aiAssistant,
              next.aiPhase == .awaitingApproval,
              previous?.aiPhase != .awaitingApproval,
              UIApplication.shared.applicationState != .active
        else { return nil }

        let titleText = String(localized: "Approval Required")
        let bodyText = next.aiCommandPreview ?? next.detail
        return AlertConfiguration(
            title: LocalizedStringResource(stringLiteral: titleText),
            body: LocalizedStringResource(stringLiteral: bodyText),
            sound: .default
        )
    }

    private func finishAIActivity(
        previousState: TamioSessionAttributes.ContentState,
        assistant: ServerAssistant
    ) {
        let finishedID = lastPrimaryAIConversationID
        lastPrimaryAIConversationID = nil

        guard let current = activeActivity() else {
            endAll()
            return
        }

        // If the conversation was deleted or cancelled before producing any reply/tool step, dismiss right away.
        guard let finishedID,
              assistant.conversation(id: finishedID) != nil,
              let session = assistant.sessionIfLoaded(for: finishedID)
        else {
            endAll()
            return
        }

        let lastUserIndex = session.messages.lastIndex(where: { $0.role == .user })
        let trailingMessages: ArraySlice<AssistantChatMessage> = if let lastUserIndex {
            session.messages[session.messages.index(after: lastUserIndex)...]
        } else {
            session.messages[...]
        }

        guard let finalMessage = trailingMessages.last,
              finalMessage.role == .assistant || finalMessage.role == .error
        else {
            endAll()
            return
        }

        let endedWithError = finalMessage.role == .error
        var finalState = previousState
        finalState.aiPhase = endedWithError ? .failed : .completed
        finalState.aiCommandPreview = nil
        finalState.detail = endedWithError
            ? String(localized: "Task failed")
            : String(localized: "Response ready")
        finalState.activeCount = 1
        finalState.backgroundSessionCount = 0

        telemetryCancellables.removeAll()
        lastTelemetryMachineID = nil
        lastState = nil
        activity = nil

        let content = ActivityContent(state: finalState, staleDate: nil)
        let holdSeconds: TimeInterval = UIApplication.shared.applicationState == .active ? 4 : 8
        let dismissAt = Date().addingTimeInterval(holdSeconds)
        nonisolated(unsafe) let target = current
        Task {
            await target.end(content, dismissalPolicy: .after(dismissAt))
        }
    }

    private func activeActivity() -> Activity<TamioSessionAttributes>? {
        if let activity, activity.activityState == .active {
            return activity
        }
        let existing = Activity<TamioSessionAttributes>.activities.first(where: { $0.activityState == .active })
        activity = existing
        return existing
    }

    // MARK: - AI Assistant Observation & State Construction

    private func pruneAIStartTimes(keeping activeIDs: Set<UUID>) {
        if activeIDs.isEmpty {
            aiRunStartedAt.removeAll()
            return
        }
        for key in aiRunStartedAt.keys where !activeIDs.contains(key) {
            aiRunStartedAt.removeValue(forKey: key)
        }
    }

    private func pickPrimaryAIConversation(
        activeIDs: Set<UUID>,
        approvalIDs: Set<UUID>,
        assistant: ServerAssistant
    ) -> UUID? {
        if !approvalIDs.isEmpty {
            if approvalIDs.contains(assistant.activeConversationID) {
                return assistant.activeConversationID
            }
            return approvalIDs.sorted(by: { lhs, rhs in
                let lDate = assistant.conversation(id: lhs)?.updatedAt ?? .distantPast
                let rDate = assistant.conversation(id: rhs)?.updatedAt ?? .distantPast
                if lDate != rDate { return lDate > rDate }
                return lhs.uuidString < rhs.uuidString
            }).first
        }

        if activeIDs.contains(assistant.activeConversationID) {
            return assistant.activeConversationID
        }

        return activeIDs.sorted(by: { lhs, rhs in
            let lDate = assistant.conversation(id: lhs)?.updatedAt ?? .distantPast
            let rDate = assistant.conversation(id: rhs)?.updatedAt ?? .distantPast
            if lDate != rDate { return lDate > rDate }
            return lhs.uuidString < rhs.uuidString
        }).first
    }

    /// Observes `@Observable` runtime changes on executing AI sessions without waking up on
    /// every streamed token chunk once a session has already entered the responding/reasoning phase.
    private func scheduleAIObservation(
        for activeIDs: Set<UUID>,
        primaryID: UUID,
        assistant: ServerAssistant
    ) {
        aiObservationGeneration &+= 1
        let generation = aiObservationGeneration

        withObservationTracking {
            _ = assistant.executingConversationIDs
            _ = assistant.activeConversationID
            _ = assistant.conversation(id: primaryID)?.title

            for id in activeIDs {
                guard let session = assistant.sessionIfLoaded(for: id) else { continue }
                _ = session.approvalGate.pendingRequest
                if id == primaryID {
                    _ = session.isStreaming
                    _ = session.activeToolStatus
                    _ = session.activeSSHOperation
                    _ = session.isCompactingContext
                    _ = session.messages.count
                    // Only register chunk-level properties while empty so phase transitions
                    // (thinking -> responding) fire immediately without per-token wakeups.
                    if session.streamText.isEmpty {
                        _ = session.streamText
                        if session.streamReasoning.isEmpty {
                            _ = session.streamReasoning
                        }
                    }
                }
            }
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, aiObservationGeneration == generation else { return }
                scheduleCoalescedAISync()
            }
        }
    }

    private func scheduleCoalescedAISync() {
        guard aiObservationResyncTask == nil else { return }
        aiObservationResyncTask = Task { @MainActor [weak self] in
            await Task.yield()
            guard let self, !Task.isCancelled else { return }
            aiObservationResyncTask = nil
            sync()
        }
    }

    private func stopAIObservation() {
        aiObservationGeneration &+= 1
        aiObservationResyncTask?.cancel()
        aiObservationResyncTask = nil
    }

    private func makeAIState(
        for conversationID: UUID,
        activeAICount: Int,
        backgroundSessionCount: Int,
        assistant: ServerAssistant
    ) -> TamioSessionAttributes.ContentState {
        let store = TamioStore.shared
        let redacted = store.machineRedacted
        let conversation = assistant.conversation(id: conversationID)
        let session = assistant.sessionIfLoaded(for: conversationID)

        let rawTitle = conversation?.title.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let defaultTitle = String(localized: "New Conversation")
        let title: String = if rawTitle.isEmpty || rawTitle == defaultTitle || rawTitle == "New Conversation" {
            String(localized: "AI Assistant")
        } else {
            Self.compactLine(rawTitle, limit: 48)
        }

        let modelName: String = {
            let label = assistant.activeModelLabel(for: conversationID)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !label.isEmpty {
                return Self.compactLine(label, limit: 36)
            }
            return Self.compactLine(assistant.activeProviderLabel, limit: 36)
        }()

        let stepCount = currentTurnToolCount(in: session)

        let phase: TamioSessionAttributes.AIPhase
        let detail: String
        var commandPreview: String?
        var targetHostsList: [String] = []

        if let request = session?.approvalGate.pendingRequest {
            phase = .awaitingApproval
            let reasonOrTitle = Self.firstNonEmpty(request.reason, request.title)
                ?? String(localized: "Approval required")
            detail = Self.compactLine(reasonOrTitle, limit: 64)
            targetHostsList = request.hosts

            let rawCommand = Self.compactLine(request.detail, limit: 72)
            if !rawCommand.isEmpty {
                if redacted != .none {
                    commandPreview = Self.compactLine(request.title, limit: 64)
                } else if Self.shellToolNames.contains(request.toolName) {
                    commandPreview = rawCommand.hasPrefix("$") ? rawCommand : "$ \(rawCommand)"
                } else {
                    commandPreview = rawCommand
                }
            }
        } else if let sshOp = session?.activeSSHOperation {
            phase = .runningTool
            let statusText = Self.firstNonEmpty(sshOp.reason, session?.activeToolStatus, sshOp.title)
                ?? String(localized: "Running command…")
            detail = Self.compactLine(statusText, limit: 64)
            targetHostsList = sshOp.hosts

            if let cmd = sshOp.command {
                let compactCmd = Self.compactLine(cmd, limit: 72)
                if !compactCmd.isEmpty {
                    if redacted != .none {
                        commandPreview = Self.compactLine(sshOp.title, limit: 64)
                    } else if sshOp.sudo, !compactCmd.hasPrefix("sudo ") {
                        commandPreview = "$ sudo \(compactCmd)"
                    } else {
                        commandPreview = "$ \(compactCmd)"
                    }
                }
            }
        } else if let session, session.isCompactingContext || session.activeToolStatus != nil {
            phase = .runningTool
            let status = session.activeToolStatus?.trimmingCharacters(in: .whitespacesAndNewlines)
            detail = Self.compactLine(
                (status?.isEmpty == false ? status! : String(localized: "Running tool…")),
                limit: 64
            )
            if let runningExec = session.messages.last(where: { $0.toolExecution?.isRunning == true })?.toolExecution {
                targetHostsList = runningExec.targetHosts
            }
        } else if let session, !session.streamText.isEmpty {
            phase = .responding
            detail = String(localized: "Writing response…")
            if let lastExec = latestTurnToolExecution(in: session) {
                targetHostsList = lastExec.targetHosts
            }
        } else {
            phase = .thinking
            if let session, !session.streamReasoning.isEmpty {
                detail = String(localized: "Reasoning…")
            } else {
                detail = String(localized: "Thinking…")
            }
            if let lastExec = latestTurnToolExecution(in: session) {
                targetHostsList = lastExec.targetHosts
            }
        }

        let targetHostsLabel = formatTargetHosts(
            explicitHosts: targetHostsList,
            scope: conversation?.targetScope,
            store: store
        )

        return .init(
            mode: .aiAssistant,
            activeCount: activeAICount,
            primaryHost: title,
            countryFlag: "",
            endpoint: modelName,
            detail: detail,
            primarySessionID: conversationID.uuidString,
            isGhostRemote: false,
            cpuPercent: nil,
            memPercent: nil,
            aiPhase: phase,
            aiStepCount: stepCount > 0 ? stepCount : nil,
            aiModelName: modelName,
            aiTargetHosts: targetHostsLabel,
            aiCommandPreview: commandPreview,
            aiStartedAt: aiRunStartedAt[conversationID] ?? Date(),
            backgroundSessionCount: backgroundSessionCount
        )
    }

    private func currentTurnToolCount(in session: ConversationSession?) -> Int {
        guard let messages = session?.messages, !messages.isEmpty else { return 0 }
        let startIndex: Int = if let lastUser = messages.lastIndex(where: { $0.role == .user }) {
            messages.index(after: lastUser)
        } else {
            messages.startIndex
        }
        guard startIndex < messages.endIndex else { return 0 }
        return messages[startIndex...].reduce(0) { count, msg in
            count + (msg.role == .toolCall ? 1 : 0)
        }
    }

    private func latestTurnToolExecution(in session: ConversationSession?) -> AssistantToolExecution? {
        guard let messages = session?.messages, !messages.isEmpty else { return nil }
        let startIndex: Int = if let lastUser = messages.lastIndex(where: { $0.role == .user }) {
            messages.index(after: lastUser)
        } else {
            messages.startIndex
        }
        guard startIndex < messages.endIndex else { return nil }
        return messages[startIndex...].reversed().compactMap(\.toolExecution).first
    }

    private func formatTargetHosts(
        explicitHosts: [String],
        scope: AssistantTargetScope?,
        store: TamioStore
    ) -> String? {
        let cleaned = explicitHosts
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        if !cleaned.isEmpty {
            if store.machineRedacted == .all {
                return cleaned.count == 1 ? "••••••" : "•••••• +\(cleaned.count - 1)"
            }
            let first = Self.compactLine(cleaned[0], limit: 22)
            return cleaned.count == 1 ? first : "\(first) +\(cleaned.count - 1)"
        }

        guard let scope else { return nil }
        switch scope {
        case .all:
            return nil
        case let .group(name):
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            return store.machineRedacted == .all ? "••••••" : Self.compactLine(trimmed, limit: 22)
        case let .hosts(ids):
            let names = ids.compactMap { id -> String? in
                let machine = store.machineGroup[id]
                guard machine.isNotPlaceholder() else { return nil }
                return machine.name
            }.sorted()
            guard !names.isEmpty else { return nil }
            if store.machineRedacted == .all {
                return names.count == 1 ? "••••••" : "•••••• +\(names.count - 1)"
            }
            let first = Self.compactLine(names[0], limit: 22)
            return names.count == 1 ? first : "\(first) +\(names.count - 1)"
        }
    }

    private static func firstNonEmpty(_ candidates: String?...) -> String? {
        for candidate in candidates {
            if let trimmed = candidate?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty {
                return trimmed
            }
        }
        return nil
    }

    private static func compactLine(_ raw: String, limit: Int) -> String {
        let singleLine = raw
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty }) ?? ""
        guard singleLine.count > limit else { return singleLine }
        return String(singleLine.prefix(max(1, limit - 1))) + "…"
    }

    // MARK: - SSH Telemetry

    private func observeTelemetry(for machineID: RDMachine.ID?) {
        guard lastTelemetryMachineID != machineID else { return }
        lastTelemetryMachineID = machineID
        telemetryCancellables.removeAll()

        guard let machineID else { return }

        if let session = LiveStatusCenter.shared.session(for: machineID) {
            subscribe(to: session)
        }
        LiveStatusCenter.shared.$sessions
            .map { $0[machineID] }
            .removeDuplicates(by: { $0?.id == $1?.id })
            .sink { [weak self] session in
                guard let self, let session, lastTelemetryMachineID == machineID else { return }
                subscribe(to: session)
                sync()
            }
            .store(in: &telemetryCancellables)
    }

    private func subscribe(to session: MonitorSession) {
        session.$lastUpdate
            .throttle(for: .seconds(3), scheduler: RunLoop.main, latest: true)
            .sink { [weak self] _ in
                self?.sync()
            }
            .store(in: &telemetryCancellables)
    }

    private func makeSSHState(for context: TerminalContext, total: Int) -> TamioSessionAttributes.ContentState {
        let machine = context.machine
        let isSaved = machine.isNotPlaceholder()
        let hostName = isSaved ? machine.name : context.navigationTitle
        let flag = isSaved ? (machine.countryFlag ?? "") : ""

        let endpoint: String
        if isSaved {
            let store = TamioStore.shared
            let identity = machine.associatedIdentity.flatMap(UUID.init(uuidString:)).map { store.identityGroup[$0] }
            let user = machine.loginUsername(with: identity)
            let portSuffix = (machine.remotePort.isEmpty || machine.remotePort == "22") ? "" : ":\(machine.remotePort)"
            endpoint = store.machineRedacted != .none ? "••••••" : "\(user)@\(machine.remoteAddress)\(portSuffix)"
        } else {
            endpoint = context.navigationSubtitle
        }

        var cpu: Int?
        var mem: Int?
        if isSaved,
           let live = LiveStatusCenter.shared.session(for: machine.id),
           live.phase == .connected,
           live.status.hasData
        {
            cpu = Int(Double(live.status.processor.summary.sumUsed).rounded())
            mem = Int(live.status.memoryUsedPercent.rounded())
        }

        return .init(
            mode: .ssh,
            activeCount: total,
            primaryHost: TamioStore.shared.machineRedacted == .all ? "••••••" : hostName,
            countryFlag: flag,
            endpoint: endpoint,
            detail: total == 1
                ? String(localized: "SSH connected")
                : String(localized: "\(total) active terminals"),
            primarySessionID: context.id.uuidString,
            isGhostRemote: false,
            cpuPercent: cpu,
            memPercent: mem
        )
    }

    func endAll() {
        stopAIObservation()
        telemetryCancellables.removeAll()
        lastTelemetryMachineID = nil
        lastPrimaryAIConversationID = nil
        aiRunStartedAt.removeAll()
        lastState = nil
        activity = nil

        let targets = Activity<TamioSessionAttributes>.activities.filter { $0.activityState == .active }
        for item in targets {
            nonisolated(unsafe) let target = item
            Task { await target.end(nil, dismissalPolicy: .immediate) }
        }
    }
}
