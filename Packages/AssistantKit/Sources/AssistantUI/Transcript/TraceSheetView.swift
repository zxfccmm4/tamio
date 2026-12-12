//
//  TraceSheetView.swift
//  AssistantUI
//
//  FlowDown-style live-updating Activity Trace sheet and step drill-down view:
//  - Live-updates from `AssistantSession` as reasoning & tool calls arrive or
//    finish while the sheet remains open (and also supports static snapshots).
//  - Drills down into any Thought or Tool Call step to inspect target chips,
//    formatted `ToolArgumentLabel` sections, and selectable results with copy.
//

import AssistantKit
import SwiftUI

public struct AssistantTraceSheetView: View {
    @Environment(\.dismiss) private var dismiss

    private let session: AssistantSession?
    private let summaryID: String?
    private let showsInlineSteps: Bool
    private let staticSummary: AssistantActivitySummary?
    private let subtitle: String?

    public init(
        session: AssistantSession,
        summaryID: String,
        showsInlineSteps: Bool = false,
        subtitle: String? = nil
    ) {
        self.session = session
        self.summaryID = summaryID
        self.showsInlineSteps = showsInlineSteps
        staticSummary = nil
        self.subtitle = subtitle
    }

    public init(summary: AssistantActivitySummary, subtitle: String? = nil) {
        session = nil
        summaryID = nil
        showsInlineSteps = summary.showsSteps
        staticSummary = summary
        self.subtitle = subtitle
    }

    private func resolveSummary() -> AssistantActivitySummary? {
        if let session, let summaryID {
            for entry in session.settledSnapshot(showsInlineSteps: showsInlineSteps).entries {
                if case let .activity(candidate) = entry, candidate.id == summaryID {
                    return candidate
                }
            }
            for entry in session.liveTailEntries(showsInlineSteps: showsInlineSteps) {
                if case let .activity(candidate) = entry, candidate.id == summaryID {
                    return candidate
                }
            }
        }
        return staticSummary
    }

    public var body: some View {
        let currentSummary = resolveSummary()
        let traceSteps = (currentSummary?.steps ?? []).map(AssistantTraceStep.init)

        NavigationStack {
            Group {
                if traceSteps.isEmpty {
                    ContentUnavailableView {
                        Label(String(localized: "No Activity Yet", bundle: .module), systemImage: "sparkles")
                    } description: {
                        Text(String(localized: "Reasoning and tool execution steps will appear here as they run.", bundle: .module))
                    }
                } else {
                    List {
                        Section {
                            ForEach(traceSteps) { step in
                                if step.hasDetail {
                                    NavigationLink(value: step) {
                                        AssistantTraceStepRow(step: step)
                                    }
                                } else {
                                    AssistantTraceStepRow(step: step)
                                }
                            }
                        } header: {
                            if let currentSummary {
                                HStack(spacing: 6) {
                                    if currentSummary.isRunning {
                                        ProgressView().controlSize(.mini)
                                    }
                                    Text(currentSummary.title)
                                }
                            }
                        } footer: {
                            if let subtitle, !subtitle.isEmpty {
                                Text(subtitle)
                            }
                        }
                    }
                    #if os(macOS)
                    .listStyle(.inset)
                    #else
                    .listStyle(.insetGrouped)
                    #endif
                }
            }
            .navigationTitle(String(localized: "Activity", bundle: .module))
            #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
            #endif
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(String(localized: "Done", bundle: .module)) {
                            dismiss()
                        }
                    }
                }
                .navigationDestination(for: AssistantTraceStep.self) { step in
                    AssistantTraceStepDetailView(step: step)
                }
        }
        #if os(macOS)
        .frame(minWidth: 520, idealWidth: 580, minHeight: 420, idealHeight: 520)
        #endif
    }
}

private struct AssistantTraceStepRow: View {
    let step: AssistantTraceStep

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            stepIcon
                .frame(width: 22, height: 22)
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(step.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)

                    Spacer(minLength: 4)

                    if case let .tool(exec, _) = step.kind {
                        statusBadge(exec)
                    }
                }

                if !step.subtitle.isEmpty {
                    Text(step.subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if case let .tool(exec, _) = step.kind, !exec.targets.isEmpty {
                    HStack(spacing: 5) {
                        ForEach(Array(exec.targets.prefix(5).enumerated()), id: \.offset) { _, target in
                            Text(target)
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.primary.opacity(0.06), in: Capsule())
                        }
                        if exec.targets.count > 5 {
                            Text("+\(exec.targets.count - 5)")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .padding(.top, 2)
                }
            }
        }
        .padding(.vertical, 3)
    }

    @ViewBuilder
    private var stepIcon: some View {
        switch step.kind {
        case .thought:
            Image(systemName: "brain.head.profile")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
        case let .tool(exec, _):
            switch exec.status {
            case .running:
                ProgressView().controlSize(.small)
            case .succeeded:
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 14))
                    .foregroundStyle(.green)
            case .failed:
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 14))
                    .foregroundStyle(.red)
            case .denied:
                Image(systemName: "hand.raised.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(.orange)
            case .cancelled:
                Image(systemName: "stop.circle.fill")
                    .font(.system(size: 14))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func statusBadge(_ exec: AssistantToolExecution) -> some View {
        HStack(spacing: 4) {
            if exec.durationMs > 0 {
                Text(exec.durationMs >= 1000 ? String(format: "%.1fs", Double(exec.durationMs) / 1000.0) : "\(exec.durationMs)ms")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.tertiary)
            }
            if exec.status != .succeeded {
                Text(statusLabel(exec.status))
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(statusColor(exec.status))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(statusColor(exec.status).opacity(0.14), in: Capsule())
            }
        }
    }

    private func statusLabel(_ status: AssistantToolExecutionStatus) -> String {
        switch status {
        case .running: String(localized: "Running", bundle: .module)
        case .succeeded: String(localized: "OK", bundle: .module)
        case .failed: String(localized: "Failed", bundle: .module)
        case .denied: String(localized: "Denied", bundle: .module)
        case .cancelled: String(localized: "Cancelled", bundle: .module)
        }
    }

    private func statusColor(_ status: AssistantToolExecutionStatus) -> Color {
        switch status {
        case .running: .accentColor
        case .succeeded: .green
        case .failed: .red
        case .denied: .orange
        case .cancelled: .secondary
        }
    }
}

public struct AssistantTraceStepDetailView: View {
    public let step: AssistantTraceStep
    @State private var copied = false
    @State private var copyResetTask: Task<Void, Never>?

    public init(step: AssistantTraceStep) {
        self.step = step
    }

    private var copyableText: String {
        switch step.kind {
        case let .thought(prose): prose
        case let .tool(_, detail): detail.plainText
        }
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                switch step.kind {
                case let .thought(prose):
                    Text(prose)
                        .font(.body)
                        .foregroundStyle(.primary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)

                case let .tool(exec, detail):
                    if !exec.targets.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(String(localized: "Targets", bundle: .module))
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 6) {
                                    ForEach(Array(exec.targets.enumerated()), id: \.offset) { _, target in
                                        HStack(spacing: 4) {
                                            Circle().fill(Color.green).frame(width: 6, height: 6)
                                            Text(target)
                                                .font(.caption.monospaced())
                                        }
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 4)
                                        .background(Color.primary.opacity(0.06), in: Capsule())
                                    }
                                }
                            }
                        }
                    }

                    ForEach(detail.sections) { section in
                        VStack(alignment: .leading, spacing: 5) {
                            if let name = section.name {
                                Text(ToolArgumentLabel.text(for: name))
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                            }
                            Text(section.value)
                                .font(section.isMonospaced ? .system(.caption, design: .monospaced) : .callout)
                                .foregroundStyle(.primary)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(10)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(
                                    Color.primary.opacity(0.045),
                                    in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                                )
                        }
                    }
                }
            }
            .padding(16)
        }
        .navigationTitle(step.title)
        #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
        #endif
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        AssistantPasteboard.copy(copyableText)
                        copyResetTask?.cancel()
                        copied = true
                        copyResetTask = Task { @MainActor in
                            try? await Task.sleep(for: .seconds(1.5))
                            guard !Task.isCancelled else { return }
                            copied = false
                        }
                    } label: {
                        Label(
                            copied ? String(localized: "Copied", bundle: .module) : String(localized: "Copy", bundle: .module),
                            systemImage: copied ? "checkmark" : "doc.on.doc"
                        )
                    }
                }
            }
            .onDisappear {
                copyResetTask?.cancel()
                copyResetTask = nil
            }
    }
}
