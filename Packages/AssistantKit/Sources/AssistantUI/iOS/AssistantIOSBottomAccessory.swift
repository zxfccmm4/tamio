//
//  AssistantIOSBottomAccessory.swift
//  AssistantUI
//
//  Live pulsing operation strip and iOS 26.1+ Liquid Glass TabView bottom accessory composer.
//

import AssistantKit
import SwiftUI
import UniformTypeIdentifiers

#if os(iOS)
    import UIKit

    // MARK: - Live Pulsing Operation Strip (iOS)

    public struct AssistantIOSLiveOperationStrip: View {
        let session: AssistantSession
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @Environment(\.scenePhase) private var scenePhase
        @Environment(\.assistantTheme) private var theme
        @State private var livePulse = false

        public init(session: AssistantSession) {
            self.session = session
        }

        public var body: some View {
            let activeOp = session.approvalGate.hasPendingRequest ? nil : session.activeOperation
            let shouldPulse = activeOp != nil && !reduceMotion && scenePhase == .active
            Group {
                if let op = activeOp {
                    VStack(spacing: 0) {
                        HStack(alignment: .top, spacing: 8) {
                            ZStack {
                                if shouldPulse {
                                    Circle()
                                        .fill(theme.accentColor.opacity(0.28))
                                        .frame(width: 14, height: 14)
                                        .scaleEffect(livePulse ? 1.35 : 0.85)
                                        .opacity(livePulse ? 0.15 : 0.85)
                                        .onAppear { syncPulse(active: shouldPulse) }
                                        .onDisappear { livePulse = false }
                                        .onChange(of: shouldPulse) { _, active in syncPulse(active: active) }
                                }
                                Circle()
                                    .fill(theme.accentColor)
                                    .frame(width: 7, height: 7)
                            }
                            .frame(width: 14, height: 14)
                            .padding(.top, 1)

                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 5) {
                                    Text(op.title)
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(theme.accentColor)
                                    if let firstTarget = op.targets.first {
                                        Text(op.targets.count > 1 ? "\(firstTarget) +\(op.targets.count - 1)" : firstTarget)
                                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                if let cmd = op.command, !cmd.isEmpty {
                                    AssistantBoundedScrollView(maxHeight: 60) {
                                        Text("$ \(cmd)")
                                            .font(.system(size: 11, design: .monospaced))
                                            .foregroundStyle(.primary)
                                            .fixedSize(horizontal: false, vertical: true)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                }
                            }

                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(theme.accentColor.opacity(0.08))
                        Divider()
                    }
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.86), value: activeOp?.id)
        }

        private func syncPulse(active: Bool) {
            if active {
                guard !livePulse else { return }
                withAnimation(.easeInOut(duration: 0.95).repeatForever(autoreverses: true)) {
                    livePulse = true
                }
            } else if livePulse {
                withAnimation(.default) {
                    livePulse = false
                }
            }
        }
    }

    // MARK: - iOS 26.1+ Liquid Glass TabView Bottom Accessory Composer

    public extension View {
        /// Attaches a floating Liquid Glass AI Assistant composer above an iOS `TabView`
        /// on iOS 26.1+, automatically hiding when the full composer or an inline tool
        /// approval card is active. On earlier iOS releases, returns the view unchanged.
        @ViewBuilder
        func assistantBottomAccessory(
            assistant: AssistantManager,
            isEnabled: Bool = true,
            placeholder: String? = nil,
            onOpenAssistant: (() -> Void)? = nil
        ) -> some View {
            if #available(iOS 26.1, *) {
                environment(\.assistantBottomAccessoryActive, isEnabled)
                    .modifier(
                        AssistantTabBarAccessoryModifier(
                            assistant: assistant,
                            isEnabled: isEnabled,
                            placeholder: placeholder,
                            onOpenAssistant: onOpenAssistant
                        )
                    )
            } else {
                self
            }
        }
    }

    @available(iOS 26.1, *)
    private struct AssistantTabBarAccessoryModifier: ViewModifier {
        @Bindable var assistant: AssistantManager
        let isEnabled: Bool
        let placeholder: String?
        let onOpenAssistant: (() -> Void)?

        func body(content: Content) -> some View {
            content
                .tabViewBottomAccessory(
                    isEnabled: isEnabled
                        && assistant.isReadyToChat
                        && !assistant.isComposerActive
                        && assistant.draftAttachments.isEmpty
                        && !assistant.activeSession.approvalGate.hasPendingRequest
                ) {
                    AssistantTabBottomAccessoryContent(
                        assistant: assistant,
                        placeholder: placeholder,
                        onOpenAssistant: onOpenAssistant
                    )
                }
        }
    }

    @available(iOS 26.1, *)
    private struct AssistantTabBottomAccessoryContent: View {
        @Environment(\.tabViewBottomAccessoryPlacement) private var placement
        @Environment(\.assistantTheme) private var theme

        @Bindable var assistant: AssistantManager
        let placeholder: String?
        let onOpenAssistant: (() -> Void)?

        private var session: AssistantSession { assistant.activeSession }
        private var isInline: Bool { placement == .inline }

        private func displayPromptText(trimmedDraft: String, isStreaming: Bool) -> String {
            if !trimmedDraft.isEmpty {
                return trimmedDraft
            }
            if isStreaming {
                return session.activeToolStatus ?? String(localized: "Thinking…", bundle: .module)
            }
            if let placeholder, !placeholder.isEmpty {
                return placeholder
            }
            return isInline
                ? String(localized: "Ask \(assistant.configuration.assistantName)…", bundle: .module)
                : String(localized: "Ask anything…", bundle: .module)
        }

        var body: some View {
            let currentSession = session
            let isStreaming = currentSession.isStreaming
            let trimmedDraft = assistant.draftText.trimmingCharacters(in: .whitespacesAndNewlines)
            let canSend = !isStreaming && !trimmedDraft.isEmpty

            HStack(spacing: 8) {
                Button {
                    assistant.isComposerActive = true
                    onOpenAssistant?()
                } label: {
                    HStack(spacing: 6) {
                        if isStreaming {
                            ProgressView().controlSize(.mini)
                        }
                        Text(displayPromptText(trimmedDraft: trimmedDraft, isStreaming: isStreaming))
                            .font(.subheadline)
                            .foregroundStyle(trimmedDraft.isEmpty && !isStreaming ? .secondary : .primary)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if isStreaming {
                    Button {
                        currentSession.stopGenerating()
                    } label: {
                        Image(systemName: "stop.fill")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.white)
                            .frame(width: 28, height: 28)
                            .background(Color.red, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(String(localized: "Stop Generating", bundle: .module))
                } else {
                    Button {
                        if canSend {
                            let text = trimmedDraft
                            assistant.draftText = ""
                            assistant.flushDraft()
                            currentSession.send(text)
                            onOpenAssistant?()
                        } else {
                            assistant.isComposerActive = true
                            onOpenAssistant?()
                        }
                    } label: {
                        Image(systemName: canSend ? "arrow.up" : "keyboard")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(canSend ? Color.white : Color.secondary)
                            .frame(width: 28, height: 28)
                            .background(
                                canSend ? theme.accentSolid : Color.primary.opacity(0.08),
                                in: Circle()
                            )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(
                        canSend
                            ? String(localized: "Send", bundle: .module)
                            : String(localized: "Type a message", bundle: .module)
                    )
                }
            }
            .padding(.horizontal, isInline ? 12 : 14)
            .padding(.vertical, isInline ? 6 : 8)
        }
    }

#endif
