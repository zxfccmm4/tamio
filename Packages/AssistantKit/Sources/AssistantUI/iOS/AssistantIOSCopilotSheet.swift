//
//  AssistantIOSCopilotSheet.swift
//  AssistantUI
//
//  Reusable half-sheet AI Copilot panel for iOS and iPadOS.
//

import AssistantKit
import SwiftUI
import UniformTypeIdentifiers

#if os(iOS)
    import UIKit

    // MARK: - Reusable Half-Sheet AI Copilot

    public struct AssistantIOSCopilotSheet: View {
        @Environment(\.dismiss) private var dismiss
        @Environment(\.assistantTheme) private var theme

        @Bindable var assistant: AssistantManager
        let title: String
        let contextBadgeTitle: String?
        let contextBadgeIcon: String
        let emptySubtitle: String?
        let quickPrompts: [AssistantPromptPreset]
        let placeholder: String?
        var codeActions: AssistantMarkdownCodeActions
        let onCaptureContext: (@MainActor () async -> AssistantAttachment?)?

        @State private var inputText = ""
        @State private var pendingAttachments: [AssistantAttachment] = []
        @State private var autoAttachContext = true
        @State private var showTemplatesSheet = false
        @Namespace private var zoomNamespace

        public init(
            assistant: AssistantManager,
            title: String? = nil,
            contextBadgeTitle: String? = nil,
            contextBadgeIcon: String = "sparkles",
            emptySubtitle: String? = nil,
            quickPrompts: [AssistantPromptPreset]? = nil,
            placeholder: String? = nil,
            codeActions: AssistantMarkdownCodeActions = AssistantMarkdownCodeActions(),
            onCaptureContext: (@MainActor () async -> AssistantAttachment?)? = nil
        ) {
            self.assistant = assistant
            self.title = title ?? assistant.configuration.assistantName
            self.contextBadgeTitle = contextBadgeTitle
            self.contextBadgeIcon = contextBadgeIcon
            self.emptySubtitle = emptySubtitle
            self.quickPrompts = quickPrompts ?? assistant.configuration.defaultWelcomePrompts
            self.placeholder = placeholder
            self.codeActions = codeActions
            self.onCaptureContext = onCaptureContext
        }

        private var session: AssistantSession { assistant.activeSession }

        private var hasContent: Bool {
            session.hasVisibleMessages
                || session.isStreaming
                || session.approvalGate.hasPendingRequest
        }

        public var body: some View {
            NavigationStack {
                VStack(spacing: 0) {
                    if !assistant.isReadyToChat {
                        ContentUnavailableView {
                            Label(String(localized: "Configure an AI Provider", bundle: .module), systemImage: "sparkles")
                        } description: {
                            Text(String(localized: "Configure Apple Intelligence or add a remote AI provider to start chatting.", bundle: .module))
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        contextHeaderBar
                        Divider()

                        if !hasContent {
                            emptyQuickActions
                        } else {
                            AssistantTranscriptView(
                                assistant: assistant,
                                session: session,
                                codeActions: codeActions,
                                zoomNamespace: zoomNamespace,
                                maxReadingWidth: nil,
                                horizontalPadding: 14,
                                bottomInset: 16,
                                compact: true,
                                defaultExpandOperations: assistant.inlineActivityStepsEnabled,
                                onEditToComposer: { text, restored in
                                    inputText = text
                                    pendingAttachments = restored
                                }
                            )
                        }

                        AssistantIOSLiveOperationStrip(session: session)

                        UnifiedComposerView(
                            assistant: assistant,
                            session: session,
                            placeholder: placeholder,
                            text: $inputText,
                            attachments: $pendingAttachments,
                            compact: true,
                            zoomNamespace: zoomNamespace,
                            onSend: { text, attached in
                                sendPrompt(text, explicitAttachments: attached)
                            },
                            leadingSettings: { EmptyView() },
                            extraAttachActions: {
                                if let onCaptureContext {
                                    Button {
                                        Task { @MainActor in
                                            if let snap = await onCaptureContext() {
                                                pendingAttachments.append(snap)
                                            }
                                        }
                                    } label: {
                                        Label(String(localized: "Attach Context", bundle: .module), systemImage: "text.viewfinder")
                                    }
                                }
                            }
                        )
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                    }
                }
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Menu {
                            Button {
                                assistant.createNewConversation()
                            } label: {
                                Label(String(localized: "New Conversation", bundle: .module), systemImage: "square.and.pencil")
                            }
                            if !assistant.templateStore.templates.isEmpty {
                                Divider()
                                Section(String(localized: "Templates", bundle: .module)) {
                                    ForEach(assistant.templateStore.templates) { template in
                                        Button {
                                            assistant.createConversation(from: template)
                                        } label: {
                                            Text("\(template.icon) \(template.name)")
                                        }
                                    }
                                }
                            }
                            Divider()
                            Button {
                                showTemplatesSheet = true
                            } label: {
                                Label(String(localized: "Manage Templates…", bundle: .module), systemImage: "slider.horizontal.3")
                            }
                        } label: {
                            Label(
                                String(localized: "New Conversation", bundle: .module),
                                systemImage: "square.and.pencil"
                            )
                        } primaryAction: {
                            assistant.createNewConversation()
                        }
                        .accessibilityLabel(String(localized: "New Conversation", bundle: .module))
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(String(localized: "Done", bundle: .module)) { dismiss() }
                    }
                }
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
            .presentationBackgroundInteraction(.enabled(upThrough: .medium))
            .assistantHapticStrength(assistant.hapticStrength)
            .sheet(isPresented: $showTemplatesSheet) {
                AssistantChatTemplatesSheet(assistant: assistant) { template in
                    _ = assistant.createConversation(from: template)
                }
            }
        }

        private var contextHeaderBar: some View {
            HStack(spacing: 8) {
                if let contextBadgeTitle, !contextBadgeTitle.isEmpty {
                    HStack(spacing: 5) {
                        Image(systemName: contextBadgeIcon)
                            .font(.caption2)
                            .foregroundStyle(theme.accentColor)
                        Text(contextBadgeTitle)
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(theme.accentFill, in: Capsule())
                }

                Spacer()

                Toggle(isOn: Binding(
                    get: { assistant.inlineActivityStepsEnabled },
                    set: { assistant.inlineActivityStepsEnabled = $0 }
                )) {
                    Label(String(localized: "Inline Steps", bundle: .module), systemImage: "list.bullet.indent")
                        .font(.caption.weight(.medium))
                }
                .toggleStyle(.button)
                .controlSize(.mini)
                .tint(assistant.inlineActivityStepsEnabled ? theme.accentColor : .secondary)

                if onCaptureContext != nil {
                    Toggle(isOn: $autoAttachContext) {
                        Label(String(localized: "Auto Context", bundle: .module), systemImage: "text.viewfinder")
                            .font(.caption.weight(.medium))
                    }
                    .toggleStyle(.button)
                    .controlSize(.mini)
                    .tint(autoAttachContext ? theme.accentColor : .secondary)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Color(uiColor: .secondarySystemBackground))
        }

        private var emptyQuickActions: some View {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let emptySubtitle, !emptySubtitle.isEmpty {
                        Text(emptySubtitle)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .padding(.top, 6)
                    }

                    ForEach(quickPrompts) { preset in
                        Button {
                            sendPrompt(preset.prompt, explicitAttachments: pendingAttachments)
                            pendingAttachments = []
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: preset.systemImage)
                                    .foregroundStyle(theme.accentColor)
                                    .frame(width: 22)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(preset.title)
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(.primary)
                                    if !preset.subtitle.isEmpty {
                                        Text(preset.subtitle)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                }
                                Spacer()
                                Image(systemName: "arrow.up.right")
                                    .font(.caption)
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(12)
                            .background(
                                Color(uiColor: .secondarySystemGroupedBackground),
                                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(16)
            }
        }

        private func sendPrompt(_ raw: String, explicitAttachments: [AssistantAttachment]) {
            let targetSession = session
            if autoAttachContext, let onCaptureContext {
                Task { @MainActor in
                    var all = explicitAttachments
                    if let snap = await onCaptureContext() {
                        all.append(snap)
                    }
                    targetSession.send(raw, attachments: all)
                }
                return
            }
            targetSession.send(raw, attachments: explicitAttachments)
        }
    }
#endif
