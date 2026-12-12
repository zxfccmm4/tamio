//
//  TamioMobileWidgets.swift
//  TamioMobileWidgets
//
//  Refined Dynamic Island and Lock Screen Live Activity for active Tamio
//  AI Assistant runs and SSH / Ghost Remote terminal sessions.
//

import ActivityKit
import SwiftUI
import WidgetKit

@main
struct TamioMobileWidgets: WidgetBundle {
    var body: some Widget {
        TamioSessionLiveActivity()
    }
}

struct TamioSessionLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: TamioSessionAttributes.self) { context in
            LockScreenLiveActivityView(context: context)
                .widgetURL(deepLinkURL(for: context.state))
                .activityBackgroundTint(backgroundTint(for: context.state))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    if context.state.mode == .aiAssistant {
                        aiExpandedLeading(state: context.state)
                    } else {
                        sshExpandedLeading(state: context.state)
                    }
                }

                DynamicIslandExpandedRegion(.trailing) {
                    if context.state.mode == .aiAssistant {
                        aiExpandedTrailing(context: context)
                    } else {
                        sshExpandedTrailing(context: context)
                    }
                }

                DynamicIslandExpandedRegion(.bottom) {
                    if context.state.mode == .aiAssistant {
                        aiExpandedBottom(state: context.state)
                    } else {
                        sshExpandedBottom(state: context.state)
                    }
                }
            } compactLeading: {
                if context.state.mode == .aiAssistant {
                    aiCompactLeading(state: context.state)
                } else {
                    sshCompactLeading(state: context.state)
                }
            } compactTrailing: {
                if context.state.mode == .aiAssistant {
                    aiCompactTrailing(context: context)
                } else {
                    sshCompactTrailing(state: context.state)
                }
            } minimal: {
                if context.state.mode == .aiAssistant {
                    aiMinimal(state: context.state)
                } else {
                    sshMinimal(state: context.state)
                }
            }
            .widgetURL(deepLinkURL(for: context.state))
        }
    }

    // MARK: - AI Assistant Dynamic Island Regions

    private func aiExpandedLeading(state: TamioSessionAttributes.ContentState) -> some View {
        let phase = state.aiPhase ?? .thinking
        return HStack(spacing: 9) {
            aiBadgeIcon(phase: phase, hasCommand: isShellPreview(state.aiCommandPreview), size: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(state.primaryHost)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)

                let subtitle = state.aiModelName ?? state.endpoint
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.62))
                        .lineLimit(1)
                }
            }
        }
        .padding(.leading, 2)
    }

    private func aiExpandedTrailing(context: ActivityViewContext<TamioSessionAttributes>) -> some View {
        let state = context.state
        let phase = state.aiPhase ?? .thinking
        let accent = aiPhaseAccentColor(phase)
        let startedAt = state.aiStartedAt ?? context.attributes.startedAt

        return VStack(alignment: .trailing, spacing: 3) {
            if isActiveAIPhase(phase) {
                HStack(spacing: 4) {
                    Circle()
                        .fill(aiPhaseDotColor(phase))
                        .frame(width: 6, height: 6)

                    Text(startedAt, style: .timer)
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.trailing)
                        .frame(minWidth: 40, alignment: .trailing)
                }
            } else {
                HStack(spacing: 4) {
                    Image(systemName: phase == .failed ? "xmark.circle.fill" : "checkmark.circle.fill")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(accent)
                    Text(phase == .failed ? String(localized: "Failed") : String(localized: "Done"))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                }
            }

            HStack(spacing: 4) {
                if isActiveAIPhase(phase) {
                    Text(aiPhaseShortBadge(phase))
                        .font(.system(size: 9.5, weight: .bold))
                        .tracking(0.4)
                        .foregroundStyle(accent)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(accent.opacity(0.22), in: Capsule())
                } else {
                    Text("Tamio AI")
                        .font(.system(size: 9.5, weight: .bold))
                        .tracking(0.4)
                        .foregroundStyle(accent)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(accent.opacity(0.22), in: Capsule())
                }

                if state.activeCount > 1 {
                    Text("×\(state.activeCount)")
                        .font(.system(size: 9.5, weight: .bold).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.85))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(.white.opacity(0.14), in: Capsule())
                }
            }
        }
        .padding(.trailing, 2)
    }

    private func aiExpandedBottom(state: TamioSessionAttributes.ContentState) -> some View {
        let phase = state.aiPhase ?? .thinking
        let accent = aiPhaseAccentColor(phase)
        let statusLine = (state.aiCommandPreview?.isEmpty == false) ? state.aiCommandPreview! : state.detail
        let isCommand = isShellPreview(state.aiCommandPreview)

        return HStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: aiBottomStatusIcon(phase: phase, isCommand: isCommand))
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(accent)

                Text(statusLine)
                    .font(isCommand ? .caption.monospaced() : .caption)
                    .foregroundStyle(.white.opacity(phase == .awaitingApproval ? 0.96 : 0.84))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if let hosts = state.aiTargetHosts, !hosts.isEmpty {
                HStack(spacing: 3) {
                    Image(systemName: "server.rack")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.60))
                    Text(hosts)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.white.opacity(0.85))
                        .lineLimit(1)
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(.white.opacity(0.10), in: Capsule())
            } else if let steps = state.aiStepCount, steps > 0 {
                Text(steps == 1 ? String(localized: "1 step") : String(localized: "\(steps) steps"))
                    .font(.system(size: 10, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.78))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(.white.opacity(0.10), in: Capsule())
            }

            if state.backgroundSessionCount > 0 {
                Text(String(localized: "\(state.backgroundSessionCount) SSH"))
                    .font(.system(size: 9.5, weight: .bold).monospacedDigit())
                    .foregroundStyle(Color(red: 0.45, green: 0.68, blue: 1.0))
                    .padding(.horizontal, 5.5)
                    .padding(.vertical, 3)
                    .background(Color(red: 0.45, green: 0.68, blue: 1.0).opacity(0.20), in: Capsule())
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            phase == .awaitingApproval ? accent.opacity(0.18) : Color.white.opacity(0.08),
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
        .overlay {
            if phase == .awaitingApproval {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(accent.opacity(0.45), lineWidth: 0.75)
            }
        }
        .padding(.top, 2)
    }

    private func aiCompactLeading(state: TamioSessionAttributes.ContentState) -> some View {
        let phase = state.aiPhase ?? .thinking
        return HStack(spacing: 4) {
            Image(systemName: aiPhaseSymbol(phase: phase, hasCommand: isShellPreview(state.aiCommandPreview)))
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(aiPhaseAccentColor(phase))
            Circle()
                .fill(aiPhaseDotColor(phase))
                .frame(width: 5, height: 5)
        }
        .padding(.leading, 2)
    }

    @ViewBuilder
    private func aiCompactTrailing(context: ActivityViewContext<TamioSessionAttributes>) -> some View {
        let state = context.state
        let phase = state.aiPhase ?? .thinking
        let accent = aiPhaseAccentColor(phase)
        let startedAt = state.aiStartedAt ?? context.attributes.startedAt

        switch phase {
        case .awaitingApproval:
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(accent)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(accent.opacity(0.25), in: Capsule())
        case .completed:
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(accent)
                .padding(.trailing, 2)
        case .failed:
            Image(systemName: "xmark.circle.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(accent)
                .padding(.trailing, 2)
        case .thinking, .runningTool, .responding:
            Text(startedAt, style: .timer)
                .font(.caption2.weight(.bold).monospacedDigit())
                .foregroundStyle(accent)
                .multilineTextAlignment(.trailing)
                .frame(maxWidth: 44, alignment: .trailing)
                .padding(.trailing, 2)
        }
    }

    private func aiMinimal(state: TamioSessionAttributes.ContentState) -> some View {
        let phase = state.aiPhase ?? .thinking
        return ZStack(alignment: .bottomTrailing) {
            Image(systemName: aiPhaseSymbol(phase: phase, hasCommand: isShellPreview(state.aiCommandPreview)))
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(aiPhaseAccentColor(phase))
            Circle()
                .fill(aiPhaseDotColor(phase))
                .frame(width: 4.5, height: 4.5)
                .offset(x: 2, y: 1)
        }
    }

    // MARK: - SSH / Ghost Remote Dynamic Island Regions

    private func sshExpandedLeading(state: TamioSessionAttributes.ContentState) -> some View {
        HStack(spacing: 9) {
            sessionBadgeIcon(isGhostRemote: state.isGhostRemote, size: 32)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    if !state.countryFlag.isEmpty {
                        Text(state.countryFlag)
                            .font(.caption)
                    }
                    Text(state.primaryHost)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                }
                if !state.endpoint.isEmpty {
                    Text(state.endpoint)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.white.opacity(0.62))
                        .lineLimit(1)
                }
            }
        }
        .padding(.leading, 2)
    }

    private func sshExpandedTrailing(context: ActivityViewContext<TamioSessionAttributes>) -> some View {
        VStack(alignment: .trailing, spacing: 3) {
            HStack(spacing: 4) {
                Circle()
                    .fill(Color.green)
                    .frame(width: 6, height: 6)
                Text(context.attributes.startedAt, style: .timer)
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.trailing)
                    .frame(minWidth: 40, alignment: .trailing)
            }

            Text(context.state.activeCount == 1 ? String(localized: "SSH LIVE") : String(localized: "\(context.state.activeCount) TABS"))
                .font(.system(size: 9.5, weight: .bold))
                .tracking(0.4)
                .foregroundStyle(sessionAccentColor(for: context.state))
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(sessionAccentColor(for: context.state).opacity(0.22), in: Capsule())
        }
        .padding(.trailing, 2)
    }

    private func sshExpandedBottom(state: TamioSessionAttributes.ContentState) -> some View {
        HStack(spacing: 10) {
            if let cpu = state.cpuPercent, let mem = state.memPercent {
                compactMetricBar(label: "CPU", percent: cpu)
                compactMetricBar(label: "MEM", percent: mem)
            } else {
                HStack(spacing: 6) {
                    Image(systemName: state.isGhostRemote ? "bolt.horizontal.fill" : "chevron.right.square.fill")
                        .font(.caption2)
                        .foregroundStyle(sessionAccentColor(for: state))
                    Text(state.detail)
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.78))
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Text("Tamio")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.45))
            }
        }
        .padding(.top, 4)
        .padding(.horizontal, 4)
    }

    private func sshCompactLeading(state: TamioSessionAttributes.ContentState) -> some View {
        HStack(spacing: 4) {
            Image(systemName: state.isGhostRemote ? "bolt.horizontal.fill" : "terminal.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(sessionAccentColor(for: state))
            Circle()
                .fill(Color.green)
                .frame(width: 5, height: 5)
        }
        .padding(.leading, 2)
    }

    @ViewBuilder
    private func sshCompactTrailing(state: TamioSessionAttributes.ContentState) -> some View {
        if let cpu = state.cpuPercent, state.activeCount == 1 {
            Text("\(cpu)%")
                .font(.caption2.weight(.bold).monospacedDigit())
                .foregroundStyle(metricColor(for: cpu))
                .padding(.trailing, 2)
        } else {
            Text("\(state.activeCount)")
                .font(.caption2.weight(.bold).monospacedDigit())
                .foregroundStyle(.white)
                .padding(.horizontal, 6)
                .padding(.vertical, 1.5)
                .background(sessionAccentColor(for: state).opacity(0.35), in: Capsule())
        }
    }

    private func sshMinimal(state: TamioSessionAttributes.ContentState) -> some View {
        ZStack(alignment: .bottomTrailing) {
            Image(systemName: state.isGhostRemote ? "bolt.horizontal.fill" : "terminal.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(sessionAccentColor(for: state))
            Circle()
                .fill(Color.green)
                .frame(width: 4.5, height: 4.5)
                .offset(x: 2, y: 1)
        }
    }

    // MARK: - Helpers

    private func deepLinkURL(for state: TamioSessionAttributes.ContentState) -> URL? {
        switch state.mode {
        case .aiAssistant:
            URL(string: "tamio://assistant/\(state.primarySessionID)")
        case .ssh, .ghostRemote:
            URL(string: "tamio://session/\(state.primarySessionID)")
        }
    }

    private func backgroundTint(for state: TamioSessionAttributes.ContentState) -> Color {
        if state.mode == .aiAssistant, state.aiPhase == .awaitingApproval {
            return Color(red: 0.16, green: 0.11, blue: 0.06).opacity(0.92)
        }
        return Color(red: 0.08, green: 0.09, blue: 0.13).opacity(0.88)
    }
}

// MARK: - Lock Screen, StandBy & Notification Banner View

private struct LockScreenLiveActivityView: View {
    let context: ActivityViewContext<TamioSessionAttributes>
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced

    var body: some View {
        Group {
            if context.state.mode == .aiAssistant {
                aiLockScreenBody
            } else {
                sshLockScreenBody
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .opacity(isLuminanceReduced ? 0.85 : 1)
    }

    private var aiLockScreenBody: some View {
        let state = context.state
        let phase = state.aiPhase ?? .thinking
        let accent = aiPhaseAccentColor(phase)
        let startedAt = state.aiStartedAt ?? context.attributes.startedAt
        let isCommand = isShellPreview(state.aiCommandPreview)
        let primaryStatus = (state.aiCommandPreview?.isEmpty == false) ? state.aiCommandPreview! : state.detail

        return VStack(alignment: .leading, spacing: 11) {
            // Top header: AI badge + conversation title & model + live timer pill
            HStack(alignment: .center, spacing: 11) {
                aiBadgeIcon(phase: phase, hasCommand: isCommand, size: 38)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text(state.primaryHost)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)

                        Text(aiPhaseShortBadge(phase))
                            .font(.system(size: 9, weight: .bold))
                            .tracking(0.5)
                            .foregroundStyle(accent)
                            .padding(.horizontal, 5.5)
                            .padding(.vertical, 1.5)
                            .background(accent.opacity(0.22), in: Capsule())
                    }

                    HStack(spacing: 5) {
                        let modelText = state.aiModelName ?? state.endpoint
                        if !modelText.isEmpty {
                            Text(modelText)
                                .font(.caption)
                                .foregroundStyle(.white.opacity(0.62))
                                .lineLimit(1)
                        }
                        if let hosts = state.aiTargetHosts, !hosts.isEmpty {
                            Text("·")
                                .font(.caption)
                                .foregroundStyle(.white.opacity(0.35))
                            HStack(spacing: 3) {
                                Image(systemName: "server.rack")
                                    .font(.system(size: 9))
                                    .foregroundStyle(.white.opacity(0.55))
                                Text(hosts)
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.white.opacity(0.75))
                                    .lineLimit(1)
                            }
                        }
                    }
                }

                Spacer(minLength: 6)

                HStack(spacing: 5) {
                    Circle()
                        .fill(aiPhaseDotColor(phase))
                        .frame(width: 6, height: 6)
                    if isActiveAIPhase(phase) {
                        Text(startedAt, style: .timer)
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.white)
                            .multilineTextAlignment(.trailing)
                            .frame(minWidth: 42, alignment: .trailing)
                    } else {
                        Text(phase == .failed ? String(localized: "Failed") : String(localized: "Done"))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(accent)
                    }
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(.white.opacity(0.10), in: Capsule())
            }

            // Bottom live execution status bar
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: aiBottomStatusIcon(phase: phase, isCommand: isCommand))
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(accent)
                    Text(primaryStatus)
                        .font(isCommand ? .caption.monospaced() : .caption)
                        .foregroundStyle(.white.opacity(phase == .awaitingApproval ? 0.96 : 0.84))
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if let steps = state.aiStepCount, steps > 0 {
                    Text(steps == 1 ? String(localized: "1 step") : String(localized: "\(steps) steps"))
                        .font(.caption2.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.78))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3.5)
                        .background(.white.opacity(0.09), in: Capsule())
                }

                if state.activeCount > 1 {
                    Text(String(localized: "\(state.activeCount) tasks"))
                        .font(.caption2.weight(.semibold).monospacedDigit())
                        .foregroundStyle(accent)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3.5)
                        .background(accent.opacity(0.18), in: Capsule())
                } else if state.backgroundSessionCount > 0 {
                    Text(String(localized: "\(state.backgroundSessionCount) SSH"))
                        .font(.caption2.weight(.semibold).monospacedDigit())
                        .foregroundStyle(Color(red: 0.45, green: 0.68, blue: 1.0))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3.5)
                        .background(Color(red: 0.45, green: 0.68, blue: 1.0).opacity(0.18), in: Capsule())
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                phase == .awaitingApproval ? accent.opacity(0.18) : Color.white.opacity(0.07),
                in: RoundedRectangle(cornerRadius: 11, style: .continuous)
            )
            .overlay {
                if phase == .awaitingApproval {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(accent.opacity(0.45), lineWidth: 0.8)
                }
            }
        }
    }

    private var sshLockScreenBody: some View {
        VStack(alignment: .leading, spacing: 11) {
            // Top header: glowing icon + server identity + live timer pill
            HStack(alignment: .center, spacing: 11) {
                sessionBadgeIcon(isGhostRemote: context.state.isGhostRemote, size: 38)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        if !context.state.countryFlag.isEmpty {
                            Text(context.state.countryFlag)
                                .font(.footnote)
                        }
                        Text(context.state.primaryHost)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)

                        Text(context.state.isGhostRemote ? String(localized: "REMOTE") : String(localized: "SSH"))
                            .font(.system(size: 9, weight: .bold))
                            .tracking(0.5)
                            .foregroundStyle(sessionAccentColor(for: context.state))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(sessionAccentColor(for: context.state).opacity(0.22), in: Capsule())
                    }

                    if !context.state.endpoint.isEmpty {
                        Text(context.state.endpoint)
                            .font(.caption.monospaced())
                            .foregroundStyle(.white.opacity(0.62))
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 6)

                HStack(spacing: 5) {
                    Circle()
                        .fill(Color.green)
                        .frame(width: 6, height: 6)
                    Text(context.attributes.startedAt, style: .timer)
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.trailing)
                        .frame(minWidth: 42, alignment: .trailing)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(.white.opacity(0.10), in: Capsule())
            }

            // Bottom telemetry / session status bar
            HStack(spacing: 10) {
                if let cpu = context.state.cpuPercent, let mem = context.state.memPercent {
                    compactMetricBar(label: "CPU", percent: cpu)
                    compactMetricBar(label: "MEM", percent: mem)
                } else {
                    HStack(spacing: 6) {
                        Image(systemName: "waveform.path.ecg")
                            .font(.caption2)
                            .foregroundStyle(sessionAccentColor(for: context.state))
                        Text(context.state.detail)
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.75))
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                }

                HStack(spacing: 4) {
                    Text("\(context.state.activeCount)")
                        .font(.caption2.weight(.bold).monospacedDigit())
                        .foregroundStyle(.white)
                    Text(context.state.activeCount == 1 ? String(localized: "session") : String(localized: "sessions"))
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.60))
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(.white.opacity(0.08), in: Capsule())
            }
        }
    }
}

// MARK: - AI Assistant Styling Helpers

private func isActiveAIPhase(_ phase: TamioSessionAttributes.AIPhase) -> Bool {
    switch phase {
    case .thinking, .runningTool, .awaitingApproval, .responding:
        true
    case .completed, .failed:
        false
    }
}

private func isShellPreview(_ text: String?) -> Bool {
    guard let text else { return false }
    return text.hasPrefix("$ ")
}

private func aiPhaseAccentColor(_ phase: TamioSessionAttributes.AIPhase) -> Color {
    switch phase {
    case .thinking:
        Color(red: 0.68, green: 0.54, blue: 1.0)
    case .runningTool:
        Color(red: 0.34, green: 0.80, blue: 0.98)
    case .awaitingApproval:
        Color(red: 1.0, green: 0.67, blue: 0.24)
    case .responding:
        Color(red: 0.44, green: 0.82, blue: 0.96)
    case .completed:
        Color(red: 0.32, green: 0.86, blue: 0.56)
    case .failed:
        Color(red: 1.0, green: 0.42, blue: 0.44)
    }
}

private func aiPhaseDotColor(_ phase: TamioSessionAttributes.AIPhase) -> Color {
    switch phase {
    case .thinking:
        Color(red: 0.72, green: 0.56, blue: 1.0)
    case .runningTool:
        Color(red: 0.28, green: 0.82, blue: 1.0)
    case .awaitingApproval:
        Color.orange
    case .responding, .completed:
        Color.green
    case .failed:
        Color.red
    }
}

private func aiPhaseGradient(_ phase: TamioSessionAttributes.AIPhase) -> [Color] {
    switch phase {
    case .thinking:
        [Color(red: 0.50, green: 0.34, blue: 0.98), Color(red: 0.30, green: 0.54, blue: 0.98)]
    case .runningTool:
        [Color(red: 0.16, green: 0.42, blue: 0.96), Color(red: 0.06, green: 0.70, blue: 0.84)]
    case .awaitingApproval:
        [Color(red: 0.96, green: 0.45, blue: 0.10), Color(red: 0.92, green: 0.68, blue: 0.12)]
    case .responding:
        [Color(red: 0.38, green: 0.40, blue: 0.96), Color(red: 0.10, green: 0.72, blue: 0.66)]
    case .completed:
        [Color(red: 0.08, green: 0.72, blue: 0.48), Color(red: 0.08, green: 0.64, blue: 0.86)]
    case .failed:
        [Color(red: 0.92, green: 0.26, blue: 0.28), Color(red: 0.96, green: 0.46, blue: 0.16)]
    }
}

private func aiPhaseSymbol(phase: TamioSessionAttributes.AIPhase, hasCommand: Bool) -> String {
    switch phase {
    case .thinking, .responding:
        "sparkles"
    case .runningTool:
        hasCommand ? "terminal.fill" : "wrench.and.screwdriver.fill"
    case .awaitingApproval:
        "hand.raised.fill"
    case .completed:
        "checkmark.circle.fill"
    case .failed:
        "exclamationmark.triangle.fill"
    }
}

private func aiBottomStatusIcon(phase: TamioSessionAttributes.AIPhase, isCommand: Bool) -> String {
    switch phase {
    case .thinking:
        "brain.head.profile"
    case .runningTool:
        isCommand ? "terminal.fill" : "gearshape.2.fill"
    case .awaitingApproval:
        "hand.raised.fill"
    case .responding:
        "text.bubble.fill"
    case .completed:
        "checkmark.circle.fill"
    case .failed:
        "exclamationmark.triangle.fill"
    }
}

private func aiPhaseShortBadge(_ phase: TamioSessionAttributes.AIPhase) -> String {
    switch phase {
    case .thinking:
        String(localized: "THINKING")
    case .runningTool:
        String(localized: "RUNNING")
    case .awaitingApproval:
        String(localized: "APPROVAL")
    case .responding:
        String(localized: "REPLYING")
    case .completed:
        String(localized: "DONE")
    case .failed:
        String(localized: "FAILED")
    }
}

private func aiBadgeIcon(phase: TamioSessionAttributes.AIPhase, hasCommand: Bool, size: CGFloat) -> some View {
    ZStack(alignment: .bottomTrailing) {
        RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
            .fill(LinearGradient(colors: aiPhaseGradient(phase), startPoint: .topLeading, endPoint: .bottomTrailing))
            .frame(width: size, height: size)
            .overlay {
                Image(systemName: aiPhaseSymbol(phase: phase, hasCommand: hasCommand))
                    .font(.system(size: size * 0.44, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .overlay {
                RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                    .strokeBorder(.white.opacity(0.20), lineWidth: 0.75)
            }

        Circle()
            .fill(aiPhaseDotColor(phase))
            .frame(width: size * 0.24, height: size * 0.24)
            .overlay {
                Circle().stroke(Color(red: 0.08, green: 0.09, blue: 0.13), lineWidth: 1.5)
            }
            .offset(x: 2, y: 2)
    }
}

// MARK: - SSH Styling Helpers

private func sessionAccentColor(for state: TamioSessionAttributes.ContentState) -> Color {
    state.isGhostRemote
        ? Color(red: 0.72, green: 0.56, blue: 1.0)
        : Color(red: 0.45, green: 0.68, blue: 1.0)
}

private func metricColor(for percent: Int) -> Color {
    if percent >= 85 { return Color(red: 1.0, green: 0.38, blue: 0.38) }
    if percent >= 65 { return Color(red: 1.0, green: 0.68, blue: 0.25) }
    return Color(red: 0.35, green: 0.85, blue: 0.55)
}

private func sessionBadgeIcon(isGhostRemote: Bool, size: CGFloat) -> some View {
    let colors: [Color] = isGhostRemote
        ? [Color(red: 0.55, green: 0.32, blue: 0.96), Color(red: 0.36, green: 0.44, blue: 0.98)]
        : [Color(red: 0.26, green: 0.46, blue: 0.98), Color(red: 0.16, green: 0.72, blue: 0.88)]

    return ZStack(alignment: .bottomTrailing) {
        RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
            .fill(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing))
            .frame(width: size, height: size)
            .overlay {
                Image(systemName: isGhostRemote ? "bolt.horizontal.fill" : "terminal.fill")
                    .font(.system(size: size * 0.44, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .overlay {
                RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                    .strokeBorder(.white.opacity(0.18), lineWidth: 0.75)
            }

        Circle()
            .fill(Color.green)
            .frame(width: size * 0.24, height: size * 0.24)
            .overlay {
                Circle().stroke(Color(red: 0.08, green: 0.09, blue: 0.13), lineWidth: 1.5)
            }
            .offset(x: 2, y: 2)
    }
}

private func compactMetricBar(label: String, percent: Int) -> some View {
    let clamped = min(max(percent, 0), 100)
    let tint = metricColor(for: clamped)
    return VStack(alignment: .leading, spacing: 3) {
        HStack(spacing: 4) {
            Text(label)
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(.white.opacity(0.55))
            Spacer(minLength: 2)
            Text("\(clamped)%")
                .font(.system(size: 10.5, weight: .bold).monospacedDigit())
                .foregroundStyle(.white.opacity(0.92))
        }
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(.white.opacity(0.12))
                Capsule()
                    .fill(tint)
                    .frame(width: max(4, geo.size.width * CGFloat(clamped) / 100))
            }
        }
        .frame(height: 4)
    }
    .frame(maxWidth: .infinity)
}
