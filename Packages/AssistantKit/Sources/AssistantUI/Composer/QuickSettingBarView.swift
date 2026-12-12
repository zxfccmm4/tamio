//
//  QuickSettingBarView.swift
//  AssistantUI
//
//  FlowDown-style QuickSettingBar + animated `AssistantSendStopButton`:
//  - Circular `+` attachment trigger (merging host `extraAttachContent` + file picker)
//  - Tools & Mode dropdown pill (Ask vs Agent, master toggle, tool groups,
//    and Inline Activity Steps toggle)
//  - Optional host `leadingContent` slot (e.g. target scope pill)
//  - Pinned Skills pill, optional Context ring pill, iOS keyboard-dismiss pill,
//    and animated morphing Send / Stop button.
//

import AssistantKit
import SwiftUI

public struct AssistantSendStopButton: View {
    public let isStreaming: Bool
    public let canSend: Bool
    public let compact: Bool
    public let onSend: () -> Void
    public let onStop: () -> Void

    @Environment(\.assistantTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var pulsing = false

    public init(
        isStreaming: Bool,
        canSend: Bool,
        compact: Bool = false,
        onSend: @escaping () -> Void,
        onStop: @escaping () -> Void
    ) {
        self.isStreaming = isStreaming
        self.canSend = canSend
        self.compact = compact
        self.onSend = onSend
        self.onStop = onStop
    }

    private var diameter: CGFloat { compact ? 28 : 32 }

    private var shouldPulse: Bool {
        isStreaming && !reduceMotion && scenePhase == .active
    }

    public var body: some View {
        Button {
            if isStreaming {
                onStop()
            } else if canSend {
                onSend()
            }
        } label: {
            ZStack {
                if shouldPulse {
                    Circle()
                        .stroke(Color.red.opacity(0.32), lineWidth: 2)
                        .frame(width: diameter + 4, height: diameter + 4)
                        .scaleEffect(pulsing ? 1.12 : 0.96)
                        .opacity(pulsing ? 0.35 : 0.9)
                        .onAppear { syncPulse() }
                        .onDisappear { pulsing = false }
                        .onChange(of: shouldPulse) { _, _ in syncPulse() }
                }

                Circle()
                    .fill(isStreaming ? Color.red : (canSend ? theme.accentColor : Color.primary.opacity(0.08)))
                    .frame(width: diameter, height: diameter)

                if isStreaming {
                    RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                        .fill(Color.white)
                        .frame(width: compact ? 9 : 10, height: compact ? 9 : 10)
                        .transition(.scale.combined(with: .opacity))
                } else {
                    Image(systemName: "arrow.up")
                        .font(.system(size: compact ? 12 : 13.5, weight: .bold))
                        .foregroundStyle(canSend ? Color.white : Color.secondary)
                        .transition(.scale.combined(with: .opacity))
                }
            }
            .frame(width: diameter + 4, height: diameter + 4)
            .animation(.snappy(duration: 0.2), value: isStreaming)
            .animation(.snappy(duration: 0.16), value: canSend)
        }
        .buttonStyle(.plain)
        .disabled(!isStreaming && !canSend)
        .help(isStreaming
            ? String(localized: "Stop Generating", bundle: .module)
            : String(localized: "Send", bundle: .module))
        .accessibilityLabel(isStreaming
            ? String(localized: "Stop Generating", bundle: .module)
            : String(localized: "Send", bundle: .module))
    }

    private func syncPulse() {
        if shouldPulse {
            guard !pulsing else { return }
            withAnimation(.easeInOut(duration: 1.05).repeatForever(autoreverses: true)) {
                pulsing = true
            }
        } else if pulsing {
            withAnimation(.default) {
                pulsing = false
            }
        }
    }
}

public struct QuickSettingBarView<LeadingContent: View, ExtraAttachContent: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.assistantTheme) private var theme

    @Bindable var assistant: AssistantManager
    let conversationID: UUID
    let isStreaming: Bool
    let canSend: Bool
    let compact: Bool
    let onAttachFiles: () -> Void
    let onPickPhotos: (() -> Void)?
    let onOpenSkills: (() -> Void)?
    let onTapContext: (() -> Void)?
    let showDismissKeyboard: Bool
    let onDismissKeyboard: (() -> Void)?
    let showVoiceButton: Bool
    let isVoiceRecording: Bool
    let onToggleVoice: (() -> Void)?
    let onSend: (() -> Void)?
    let onStop: (() -> Void)?
    let leadingContent: () -> LeadingContent
    let extraAttachContent: () -> ExtraAttachContent

    public init(
        assistant: AssistantManager,
        conversationID: UUID,
        isStreaming: Bool = false,
        canSend: Bool = false,
        compact: Bool = false,
        onAttachFiles: @escaping () -> Void,
        onPickPhotos: (() -> Void)? = nil,
        onOpenSkills: (() -> Void)? = nil,
        onTapContext: (() -> Void)? = nil,
        showDismissKeyboard: Bool = false,
        onDismissKeyboard: (() -> Void)? = nil,
        showVoiceButton: Bool = false,
        isVoiceRecording: Bool = false,
        onToggleVoice: (() -> Void)? = nil,
        onSend: (() -> Void)? = nil,
        onStop: (() -> Void)? = nil,
        @ViewBuilder leadingContent: @escaping () -> LeadingContent,
        @ViewBuilder extraAttachContent: @escaping () -> ExtraAttachContent
    ) {
        self.assistant = assistant
        self.conversationID = conversationID
        self.isStreaming = isStreaming
        self.canSend = canSend
        self.compact = compact
        self.onAttachFiles = onAttachFiles
        self.onPickPhotos = onPickPhotos
        self.onOpenSkills = onOpenSkills
        self.onTapContext = onTapContext
        self.showDismissKeyboard = showDismissKeyboard
        self.onDismissKeyboard = onDismissKeyboard
        self.showVoiceButton = showVoiceButton
        self.isVoiceRecording = isVoiceRecording
        self.onToggleVoice = onToggleVoice
        self.onSend = onSend
        self.onStop = onStop
        self.leadingContent = leadingContent
        self.extraAttachContent = extraAttachContent
    }

    private var pillBackground: Color {
        Color.primary.opacity(colorScheme == .dark ? 0.09 : 0.055)
    }

    public var body: some View {
        let conv = assistant.conversation(id: conversationID)
        let mode = conv?.effectiveMode ?? .agent
        let convToolsEnabled = conv?.effectiveToolsEnabled ?? true
        let toolsOn = convToolsEnabled && !assistant.enabledToolGroupIDs.isEmpty
        let pinnedSkillIDs = conv?.pinnedSkillIDs ?? []

        HStack(spacing: compact ? 6 : 7) {
            attachControl

            if assistant.configuration.supportsAskMode || !assistant.availableToolGroups.isEmpty {
                toolsAndModeMenu(mode: mode, convToolsEnabled: convToolsEnabled, toolsOn: toolsOn)
            }

            leadingContent()

            if onOpenSkills != nil || !assistant.skillStore.skills.isEmpty {
                skillsPill(pinnedSkillIDs: pinnedSkillIDs)
            }

            if let onTapContext {
                contextButton(action: onTapContext)
            }

            if showDismissKeyboard, let onDismissKeyboard {
                Button(action: onDismissKeyboard) {
                    Image(systemName: "keyboard.chevron.compact.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .background(pillBackground, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(String(localized: "Hide Keyboard", bundle: .module))
            }

            Spacer(minLength: 4)

            if showVoiceButton, let onToggleVoice {
                Button(action: onToggleVoice) {
                    Image(systemName: isVoiceRecording ? "waveform.circle.fill" : "mic")
                        .font(.system(size: compact ? 12.5 : 13.5, weight: .semibold))
                        .foregroundStyle(isVoiceRecording ? Color.red : Color.secondary)
                        .frame(width: compact ? 26 : 30, height: compact ? 26 : 30)
                        .background(
                            isVoiceRecording ? Color.red.opacity(0.14) : pillBackground,
                            in: Circle()
                        )
                }
                .buttonStyle(.plain)
                .help(isVoiceRecording
                    ? String(localized: "Stop Dictation", bundle: .module)
                    : String(localized: "Voice Input", bundle: .module))
                .accessibilityLabel(isVoiceRecording
                    ? String(localized: "Stop Dictation", bundle: .module)
                    : String(localized: "Voice Input", bundle: .module))
            }

            if let onSend, let onStop {
                AssistantSendStopButton(
                    isStreaming: isStreaming,
                    canSend: canSend,
                    compact: compact,
                    onSend: onSend,
                    onStop: onStop
                )
            }
        }
        .padding(.horizontal, compact ? 9 : 11)
        .padding(.bottom, compact ? 8 : 9)
    }

    @ViewBuilder
    private var attachControl: some View {
        if ExtraAttachContent.self == EmptyView.self, onPickPhotos == nil {
            Button(action: onAttachFiles) {
                Image(systemName: "plus")
                    .font(.system(size: compact ? 11.5 : 12.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: compact ? 25 : 28, height: compact ? 25 : 28)
                    .background(pillBackground, in: Circle())
            }
            .buttonStyle(.plain)
            .help(String(localized: "Attach Files or Images…", bundle: .module))
            .accessibilityLabel(String(localized: "Attach", bundle: .module))
        } else {
            Menu {
                extraAttachContent()
                if let onPickPhotos {
                    Button(action: onPickPhotos) {
                        Label(String(localized: "Photo Library…", bundle: .module), systemImage: "photo.on.rectangle")
                    }
                }
                Button(action: onAttachFiles) {
                    Label(String(localized: "Attach Files or Images…", bundle: .module), systemImage: "paperclip")
                }
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: compact ? 11.5 : 12.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: compact ? 25 : 28, height: compact ? 25 : 28)
                    .background(pillBackground, in: Circle())
            }
            #if os(macOS)
            .menuStyle(.borderlessButton)
            .fixedSize()
            #endif
            .accessibilityLabel(String(localized: "Attach", bundle: .module))
        }
    }

    private func toolsAndModeMenu(
        mode: AssistantInteractionMode,
        convToolsEnabled: Bool,
        toolsOn: Bool
    ) -> some View {
        let activeTools = mode == .agent && toolsOn
        return Menu {
            if assistant.configuration.supportsAskMode {
                Section(String(localized: "Mode", bundle: .module)) {
                    Button {
                        assistant.setInteractionMode(.agent, for: conversationID)
                    } label: {
                        Label(
                            String(localized: "Agent (Tools & Commands)", bundle: .module),
                            systemImage: mode == .agent ? "checkmark" : "bolt.shield"
                        )
                    }
                    Button {
                        assistant.setInteractionMode(.ask, for: conversationID)
                    } label: {
                        Label(
                            String(localized: "Ask (Read-Only)", bundle: .module),
                            systemImage: mode == .ask ? "checkmark" : "bubble.left"
                        )
                    }
                }
            }

            if mode == .agent, !assistant.availableToolGroups.isEmpty {
                Section(String(localized: "Tools", bundle: .module)) {
                    Button {
                        assistant.setToolsEnabled(!convToolsEnabled, for: conversationID)
                    } label: {
                        Label(
                            convToolsEnabled
                                ? String(localized: "Disable All Tools", bundle: .module)
                                : String(localized: "Enable Tools", bundle: .module),
                            systemImage: convToolsEnabled ? "checkmark.circle.fill" : "circle"
                        )
                    }

                    ForEach(assistant.availableToolGroups) { group in
                        let enabled = assistant.enabledToolGroupIDs.contains(group.id)
                        Button {
                            assistant.toggleToolGroup(group.id, in: conversationID)
                        } label: {
                            Label(
                                group.displayName,
                                systemImage: enabled ? "checkmark" : group.systemImage
                            )
                        }
                    }
                }
            }

            Divider()

            Button {
                assistant.inlineActivityStepsEnabled.toggle()
            } label: {
                Label(
                    String(localized: "Show Activity Steps Inline", bundle: .module),
                    systemImage: assistant.inlineActivityStepsEnabled ? "checkmark" : "list.bullet.indent"
                )
            }

            #if os(macOS)
                Divider()

                Section(String(localized: "Composer", bundle: .module)) {
                    Button {
                        assistant.composerSendBehavior = assistant.composerSendBehavior == .returnToSend
                            ? .commandReturnToSend
                            : .returnToSend
                    } label: {
                        Label(
                            assistant.composerSendBehavior == .commandReturnToSend
                                ? String(localized: "⌘ + Return to Send", bundle: .module)
                                : String(localized: "Return to Send", bundle: .module),
                            systemImage: "return"
                        )
                    }

                    Button {
                        assistant.pasteLargeTextAsAttachment.toggle()
                    } label: {
                        Label(
                            String(localized: "Paste Large Text as File", bundle: .module),
                            systemImage: assistant.pasteLargeTextAsAttachment ? "checkmark" : "doc.text"
                        )
                    }
                }
            #endif
        } label: {
            HStack(spacing: 4) {
                Image(systemName: mode == .ask ? "bubble.left" : "wrench.and.screwdriver")
                    .font(.system(size: compact ? 10 : 11, weight: .semibold))
                Text(
                    mode == .ask
                        ? String(localized: "Ask", bundle: .module)
                        : (activeTools
                            ? String(localized: "Tools (\(assistant.enabledToolGroupIDs.count))", bundle: .module)
                            : String(localized: "Tools Off", bundle: .module))
                )
                .font(.caption2.weight(.semibold))
            }
            .foregroundStyle(activeTools ? theme.accentColor : .secondary)
            .padding(.horizontal, compact ? 8 : 9)
            .padding(.vertical, compact ? 5 : 6)
            .background(activeTools ? theme.accentFill : pillBackground, in: Capsule())
        }
        #if os(macOS)
        .menuStyle(.borderlessButton)
        .fixedSize()
        #endif
    }

    @ViewBuilder
    private func skillsPill(pinnedSkillIDs: Set<String>) -> some View {
        let pinnedCount = pinnedSkillIDs.count
        if let onOpenSkills {
            Button(action: onOpenSkills) {
                HStack(spacing: 4) {
                    Image(systemName: pinnedCount > 0 ? "wand.and.stars.inverse" : "wand.and.stars")
                        .font(.system(size: compact ? 10 : 11, weight: .semibold))
                    if pinnedCount > 0 {
                        Text("\(pinnedCount)")
                            .font(.caption2.weight(.semibold).monospacedDigit())
                    }
                }
                .foregroundStyle(pinnedCount > 0 ? theme.accentColor : .secondary)
                .padding(.horizontal, compact ? 8 : 9)
                .padding(.vertical, compact ? 5 : 6)
                .background(pinnedCount > 0 ? theme.accentFill : pillBackground, in: Capsule())
            }
            .buttonStyle(.plain)
            .help(String(localized: "Skills", bundle: .module))
            .accessibilityLabel(String(localized: "Skills", bundle: .module))
        } else {
            Menu {
                ForEach(assistant.skillStore.enabledSkills.prefix(16)) { skill in
                    let isPinned = pinnedSkillIDs.contains(skill.id)
                    Button {
                        if conversationID == assistant.activeConversationID {
                            assistant.togglePinnedSkill(skill.id)
                        }
                    } label: {
                        Label(skill.name, systemImage: isPinned ? "checkmark" : "wand.and.stars")
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: pinnedCount > 0 ? "wand.and.stars.inverse" : "wand.and.stars")
                        .font(.system(size: compact ? 10 : 11, weight: .semibold))
                    if pinnedCount > 0 {
                        Text("\(pinnedCount)")
                            .font(.caption2.weight(.semibold).monospacedDigit())
                    }
                }
                .foregroundStyle(pinnedCount > 0 ? theme.accentColor : .secondary)
                .padding(.horizontal, compact ? 8 : 9)
                .padding(.vertical, compact ? 5 : 6)
                .background(pinnedCount > 0 ? theme.accentFill : pillBackground, in: Capsule())
            }
            #if os(macOS)
            .menuStyle(.borderlessButton)
            .fixedSize()
            #endif
        }
    }

    private func contextButton(action: @escaping () -> Void) -> some View {
        let snapshot = assistant.cachedContextUsage(for: conversationID)
        let ratio: Double = snapshot.budget > 0
            ? min(1.0, Double(snapshot.usedTokens) / Double(snapshot.budget))
            : 0
        let pct = Int((ratio * 100).rounded())
        let ringColor: Color = ratio >= 0.90
            ? AssistantTheme.dangerColor
            : (ratio >= 0.75 ? AssistantTheme.warningColor : theme.accentColor)

        return Button(action: action) {
            HStack(spacing: 5) {
                ZStack {
                    Circle()
                        .stroke(Color.primary.opacity(0.14), lineWidth: 1.7)
                    Circle()
                        .trim(from: 0, to: max(0.06, ratio))
                        .stroke(ringColor, style: StrokeStyle(lineWidth: 1.7, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
                .frame(width: 11, height: 11)

                Text("\(pct)%")
                    .font(.caption2.weight(.medium).monospacedDigit())
                    .foregroundStyle(ratio >= 0.75 ? ringColor : .secondary)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, compact ? 5 : 6)
            .background(
                ratio >= 0.75 ? ringColor.opacity(0.14) : pillBackground,
                in: Capsule()
            )
        }
        .buttonStyle(.plain)
        .help(String(localized: "Context Budget", bundle: .module))
    }
}

public extension QuickSettingBarView where LeadingContent == EmptyView, ExtraAttachContent == EmptyView {
    init(
        assistant: AssistantManager,
        conversationID: UUID,
        onAttachFiles: @escaping () -> Void,
        onOpenSkills: (() -> Void)? = nil,
        onTapContext: (() -> Void)? = nil
    ) {
        self.init(
            assistant: assistant,
            conversationID: conversationID,
            onAttachFiles: onAttachFiles,
            onOpenSkills: onOpenSkills,
            onTapContext: onTapContext,
            leadingContent: { EmptyView() },
            extraAttachContent: { EmptyView() }
        )
    }
}

public extension QuickSettingBarView where ExtraAttachContent == EmptyView {
    init(
        assistant: AssistantManager,
        conversationID: UUID,
        onAttachFiles: @escaping () -> Void,
        onOpenSkills: (() -> Void)? = nil,
        onTapContext: (() -> Void)? = nil,
        @ViewBuilder leadingContent: @escaping () -> LeadingContent
    ) {
        self.init(
            assistant: assistant,
            conversationID: conversationID,
            onAttachFiles: onAttachFiles,
            onOpenSkills: onOpenSkills,
            onTapContext: onTapContext,
            leadingContent: leadingContent,
            extraAttachContent: { EmptyView() }
        )
    }
}
