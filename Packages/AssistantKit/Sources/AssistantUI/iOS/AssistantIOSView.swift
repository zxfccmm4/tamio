//
//  AssistantIOSView.swift
//  AssistantUI
//
//  Drop-in iOS / iPadOS Assistant view, iOS 26.1+ Liquid Glass floating
//  `.assistantBottomAccessory(...)` tab-bar composer, and half-sheet
//  `AssistantIOSCopilotSheet`:
//  - Navigation toolbar with background activity badge, brand-rich Provider
//    Switcher menu, pinned Skills indicator, Conversation Actions menu
//    (Rename, Pin, Compact, Compress, Duplicate, ShareLink Markdown, Metal
//    disintegration Delete), and New Conversation button
//  - Onboarding setup view with featured 5-brand icon strip
//  - Rich welcome screen with model picker pill, 2×2 tinted prompt cards,
//    Skills & History pills, and privacy footnote
//  - Horizontal pinned skills strip, live pulsing operation banner, and
//    seamless Liquid Glass tab-bar accessory morphing
//

import AssistantKit
import SwiftUI
import UniformTypeIdentifiers

#if os(iOS)
    import UIKit

    // MARK: - Bottom Accessory Environment Propagation

    private struct AssistantBottomAccessoryActiveKey: EnvironmentKey {
        static let defaultValue = false
    }

    extension EnvironmentValues {
        var assistantBottomAccessoryActive: Bool {
            get { self[AssistantBottomAccessoryActiveKey.self] }
            set { self[AssistantBottomAccessoryActiveKey.self] = newValue }
        }
    }

    // MARK: - iOS Onboarding Setup View

    public struct AssistantIOSSetupView: View {
        @Bindable var assistant: AssistantManager
        let onConfigure: () -> Void

        public init(assistant: AssistantManager, onConfigure: @escaping () -> Void) {
            self.assistant = assistant
            self.onConfigure = onConfigure
        }

        public var body: some View {
            VStack(spacing: 24) {
                Spacer()

                HStack(spacing: 10) {
                    AIProviderBadgeView(kind: .openAI, badgeSize: .regular)
                    AIProviderBadgeView(kind: .anthropic, badgeSize: .regular)
                    AIProviderBadgeView(kind: .gemini, badgeSize: .regular)
                    AIProviderBadgeView(kind: .deepSeek, badgeSize: .regular)
                    AIProviderBadgeView(kind: .ollama, badgeSize: .regular)
                }
                .assistantPop()

                VStack(spacing: 8) {
                    Text(String(localized: "Configure an AI Provider", bundle: .module))
                        .font(.title3.bold())
                        .foregroundStyle(.primary)

                    Text(String(localized: "Configure Apple Intelligence or add a remote AI provider to start chatting.", bundle: .module))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                }

                Button(action: onConfigure) {
                    Label(String(localized: "Configure AI Providers…", bundle: .module), systemImage: "slider.horizontal.3")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                }
                .buttonStyle(.borderedProminent)

                if !assistant.configuration.privacyFootnote.isEmpty {
                    Label(assistant.configuration.privacyFootnote, systemImage: "lock.shield")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                }

                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private enum AssistantIOSWelcomePalette {
        static let cardTints: [Color] = [.green, .orange, .blue, .purple]
    }

    // MARK: - Complete Drop-In iOS / iPadOS View

    public struct AssistantIOSView<
        ScopeLeadingSettings: View,
        ExtraAttachActions: View,
        WelcomeSubtitle: View
    >: View {
        @Environment(\.colorScheme) private var colorScheme
        @Environment(\.horizontalSizeClass) private var sizeClass
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @Environment(\.assistantTheme) private var theme
        @Environment(\.assistantBottomAccessoryActive) private var hasBottomAccessory

        @Bindable var assistant: AssistantManager
        var codeActions: AssistantMarkdownCodeActions
        let leadingComposerSettings: () -> ScopeLeadingSettings
        let extraAttachActions: () -> ExtraAttachActions
        let welcomeSubtitle: () -> WelcomeSubtitle

        @State private var disintegration = AssistantDisintegrationController()
        @State private var showHistorySheet = false
        @State private var showModelPicker = false
        @State private var modelPickerZoomSourceID: String?
        @State private var pendingOpenProvidersAfterModelPicker = false
        @State private var showProvidersSheet = false
        @State private var showSkillsSheet = false
        @State private var showTemplatesSheet = false
        @State private var showExportImageSheet = false
        @State private var showRenameSheet = false
        @State private var toastMessage: String?
        @State private var toastTask: Task<Void, Never>?
        @State private var focusRequestToken = 0
        @Namespace private var zoomNamespace

        public init(
            assistant: AssistantManager,
            codeActions: AssistantMarkdownCodeActions = AssistantMarkdownCodeActions(),
            @ViewBuilder leadingComposerSettings: @escaping () -> ScopeLeadingSettings,
            @ViewBuilder extraAttachActions: @escaping () -> ExtraAttachActions,
            @ViewBuilder welcomeSubtitle: @escaping () -> WelcomeSubtitle
        ) {
            self.assistant = assistant
            self.codeActions = codeActions
            self.leadingComposerSettings = leadingComposerSettings
            self.extraAttachActions = extraAttachActions
            self.welcomeSubtitle = welcomeSubtitle
        }

        private var activeConversation: AssistantConversation { assistant.activeConversation }
        private var activeSession: AssistantSession { assistant.activeSession }
        private var providerStore: AIProviderStore { assistant.providerStore }
        private var skillStore: AssistantSkillStore { assistant.skillStore }

        private var effectiveSelection: AIActiveSelection {
            assistant.effectiveSelection(for: activeConversation.id)
        }

        private var activeIconSource: AIProviderIconSource {
            AIProviderIconSource.from(selection: effectiveSelection, store: providerStore)
        }

        private var activeCustomProvider: AIProviderConfig? {
            if case let .custom(id) = effectiveSelection {
                return assistant.resolvedProviderConfig(for: activeConversation.id, providerId: id)
            }
            return nil
        }

        private var hasContent: Bool {
            activeSession.hasVisibleMessages
                || activeSession.approvalGate.hasPendingRequest
                || activeSession.isStreaming
                || activeSession.isLoadingMessages
        }

        private var usesTabBarAccessoryComposer: Bool {
            if #available(iOS 26.1, *) {
                return hasBottomAccessory && sizeClass == .compact
            }
            return false
        }

        private var hasActiveModalSheet: Bool {
            showHistorySheet
                || showModelPicker
                || showProvidersSheet
                || showSkillsSheet
                || showTemplatesSheet
                || showExportImageSheet
                || showRenameSheet
        }

        public var body: some View {
            NavigationStack {
                Group {
                    if !assistant.isReadyToChat {
                        AssistantIOSSetupView(assistant: assistant) {
                            showProvidersSheet = true
                        }
                    } else {
                        chatContent
                    }
                }
                .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
                .navigationTitle("")
                .navigationBarTitleDisplayMode(.inline)
                .overlay(alignment: .top) {
                    if let toastMessage {
                        Text(toastMessage)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(theme.accentSolid, in: Capsule())
                            .padding(.top, 8)
                            .transition(.move(edge: .top).combined(with: .opacity))
                    }
                }
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button {
                            showHistorySheet = true
                        } label: {
                            ZStack(alignment: .topTrailing) {
                                Image(systemName: "clock.arrow.circlepath")
                                if assistant.backgroundActivityCount > 0 {
                                    Circle()
                                        .fill(Color.orange)
                                        .frame(width: 7, height: 7)
                                        .offset(x: 3, y: -2)
                                }
                            }
                        }
                        .accessibilityLabel(String(localized: "Conversations", bundle: .module))
                    }

                    if #available(iOS 26.0, *) {
                        ToolbarSpacer(.fixed, placement: .topBarLeading)
                    }

                    ToolbarItem(placement: .topBarLeading) {
                        providerSwitcherMenu
                    }

                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            Button {
                                showSkillsSheet = true
                            } label: {
                                Label(
                                    assistant.pinnedSkillIDs.isEmpty
                                        ? String(localized: "Skills", bundle: .module)
                                        : String(localized: "Skills (\(assistant.pinnedSkillIDs.count))", bundle: .module),
                                    systemImage: assistant.pinnedSkillIDs.isEmpty ? "wand.and.stars" : "wand.and.stars.inverse"
                                )
                            }

                            if hasContent {
                                Divider()

                                Button {
                                    showRenameSheet = true
                                } label: {
                                    Label(String(localized: "Rename…", bundle: .module), systemImage: "pencil")
                                }

                                Button {
                                    assistant.togglePin(activeConversation.id)
                                } label: {
                                    Label(
                                        activeConversation.isPinned
                                            ? String(localized: "Unpin", bundle: .module)
                                            : String(localized: "Pin", bundle: .module),
                                        systemImage: activeConversation.isPinned ? "pin.slash" : "pin"
                                    )
                                }

                                Button {
                                    activeSession.compactContextNow()
                                } label: {
                                    Label(String(localized: "Compact Context", bundle: .module), systemImage: "arrow.triangle.2.circlepath")
                                }
                                .disabled(activeSession.isStreaming || activeSession.isCompactingContext)

                                Button {
                                    assistant.compressConversation(activeConversation.id)
                                } label: {
                                    Label(String(localized: "Compress into New Chat", bundle: .module), systemImage: "arrow.down.right.and.arrow.up.left")
                                }
                                .disabled(activeSession.isStreaming)

                                Button {
                                    _ = assistant.duplicateConversation(activeConversation.id)
                                } label: {
                                    Label(String(localized: "Duplicate", bundle: .module), systemImage: "plus.square.on.square")
                                }

                                ShareLink(
                                    item: AssistantMarkdownTransferable(
                                        assistant: assistant,
                                        conversationID: activeConversation.id,
                                        title: activeConversation.title
                                    ),
                                    preview: SharePreview(activeConversation.title)
                                ) {
                                    Label(String(localized: "Export Markdown", bundle: .module), systemImage: "square.and.arrow.up")
                                }

                                Button {
                                    let targetID = activeConversation.id
                                    Task { @MainActor in
                                        let md = await assistant.exportMarkdownAsync(for: targetID)
                                        AssistantPasteboard.copy(md)
                                        flashToast(String(localized: "Copied as Markdown", bundle: .module))
                                    }
                                } label: {
                                    Label(String(localized: "Copy as Markdown", bundle: .module), systemImage: "doc.on.doc")
                                }

                                Button {
                                    let msgs = assistant.session(for: activeConversation.id).messages
                                    let title = activeConversation.title
                                    let subtitle = assistant.activeModelLabel(for: activeConversation.id)
                                    let currentTheme = theme
                                    let currentScheme = colorScheme
                                    Task { @MainActor in
                                        if let png = await AssistantConversationCapture.renderPNGDataAsync(
                                            title: title,
                                            subtitle: subtitle,
                                            messages: msgs,
                                            theme: currentTheme,
                                            colorScheme: currentScheme
                                        ) {
                                            AssistantPasteboard.copyImage(png)
                                            flashToast(String(localized: "Copied as Image", bundle: .module))
                                        }
                                    }
                                } label: {
                                    Label(String(localized: "Copy as Image", bundle: .module), systemImage: "photo")
                                }

                                Button {
                                    showExportImageSheet = true
                                } label: {
                                    Label(String(localized: "Export Image…", bundle: .module), systemImage: "photo.badge.arrow.down")
                                }

                                Divider()

                                Button(role: .destructive) {
                                    let targetID = activeConversation.id
                                    disintegration.disintegrate(
                                        id: targetID,
                                        reduceMotion: reduceMotion,
                                        toast: AssistantDisintegrationController.conversationDeletedToast
                                    ) {
                                        assistant.deleteConversation(targetID)
                                    }
                                } label: {
                                    Label(String(localized: "Delete Conversation", bundle: .module), systemImage: "trash")
                                }
                            } else {
                                Divider()

                                Button {
                                    showTemplatesSheet = true
                                } label: {
                                    Label(String(localized: "Manage Templates…", bundle: .module), systemImage: "slider.horizontal.3")
                                }

                                Button {
                                    showProvidersSheet = true
                                } label: {
                                    Label(String(localized: "Manage AI Providers…", bundle: .module), systemImage: "cpu")
                                }
                            }
                        } label: {
                            Label(
                                String(localized: "Conversation Actions", bundle: .module),
                                systemImage: "ellipsis.circle"
                            )
                        }
                        .accessibilityLabel(String(localized: "Conversation Actions", bundle: .module))
                    }

                    ToolbarItem(placement: .topBarTrailing) {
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
                }
                .task {
                    await providerStore.refreshAppleIntelligenceAvailability()
                }
                .onDisappear {
                    toastTask?.cancel()
                    toastTask = nil
                    assistant.isComposerActive = false
                }
                .sheet(isPresented: $showHistorySheet) {
                    AssistantIOSHistoryView(assistant: assistant)
                }
                .sheet(
                    isPresented: $showModelPicker,
                    onDismiss: {
                        modelPickerZoomSourceID = nil
                        if pendingOpenProvidersAfterModelPicker {
                            pendingOpenProvidersAfterModelPicker = false
                            showProvidersSheet = true
                        }
                    }
                ) {
                    AssistantIOSModelPickerSheet(
                        assistant: assistant,
                        conversationID: activeConversation.id,
                        onManageProviders: {
                            pendingOpenProvidersAfterModelPicker = true
                            showModelPicker = false
                        }
                    )
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
                    .assistantZoomTransitionDestination(
                        id: modelPickerZoomSourceID ?? "welcome-model-pill",
                        in: modelPickerZoomSourceID != nil ? zoomNamespace : nil
                    )
                }
                .sheet(isPresented: $showProvidersSheet) {
                    NavigationStack {
                        AssistantIOSProvidersView(assistant: assistant, showsDoneButton: true)
                    }
                }
                .sheet(isPresented: $showSkillsSheet) {
                    NavigationStack {
                        AssistantIOSSkillsView(assistant: assistant, showsDoneButton: true)
                    }
                }
                .sheet(isPresented: $showRenameSheet) {
                    AssistantIOSRenameSheet(assistant: assistant, conversation: activeConversation)
                }
                .sheet(isPresented: $showTemplatesSheet) {
                    AssistantChatTemplatesSheet(assistant: assistant) { template in
                        _ = assistant.createConversation(from: template)
                    }
                }
                .sheet(isPresented: $showExportImageSheet) {
                    AssistantConversationExportSheet(
                        title: activeConversation.title,
                        subtitle: assistant.activeModelLabel(for: activeConversation.id),
                        messages: assistant.session(for: activeConversation.id).messages
                    )
                }
            }
            .assistantHapticStrength(assistant.hapticStrength)
        }

        // MARK: - Provider Switcher Menu

        private var providerSwitcherMenu: some View {
            let enabledProviders = providerStore.enabledProviders
            return Menu {
                if let active = activeCustomProvider {
                    Section(active.name) {
                        Button {
                            modelPickerZoomSourceID = nil
                            showModelPicker = true
                        } label: {
                            Label(
                                String(localized: "Switch Model (\(active.model))…", bundle: .module),
                                systemImage: "cpu"
                            )
                        }
                    }
                } else if !enabledProviders.isEmpty {
                    Button {
                        modelPickerZoomSourceID = nil
                        showModelPicker = true
                    } label: {
                        Label(
                            String(localized: "Switch Model", bundle: .module),
                            systemImage: "cpu"
                        )
                    }
                }

                if providerStore.isAppleIntelligenceReady {
                    Button {
                        AssistantHaptics.play(.selection, strength: assistant.hapticStrength)
                        assistant.setActiveConversationProvider(.appleIntelligence)
                    } label: {
                        Label(
                            String(localized: "Apple Intelligence (On-Device)", bundle: .module),
                            systemImage: effectiveSelection == .appleIntelligence ? "checkmark" : "sparkles"
                        )
                    }
                }

                if providerStore.isPrivateCloudComputeReady {
                    Button {
                        AssistantHaptics.play(.selection, strength: assistant.hapticStrength)
                        assistant.setActiveConversationProvider(.applePrivateCloudCompute)
                    } label: {
                        Label(
                            String(localized: "Apple Intelligence (PCC)", bundle: .module),
                            systemImage: effectiveSelection == .applePrivateCloudCompute ? "checkmark" : "cloud"
                        )
                    }
                }

                if !enabledProviders.isEmpty {
                    Section(String(localized: "AI Providers", bundle: .module)) {
                        ForEach(enabledProviders) { provider in
                            let selected = effectiveSelection == .custom(providerId: provider.id)
                            Button {
                                AssistantHaptics.play(.selection, strength: assistant.hapticStrength)
                                assistant.setActiveConversationProvider(
                                    .custom(providerId: provider.id),
                                    modelOverride: provider.model
                                )
                            } label: {
                                AIProviderMenuLabel(
                                    title: selected ? "✓ \(provider.name) (\(provider.model))" : "\(provider.name) (\(provider.model))",
                                    selection: .custom(providerId: provider.id),
                                    providerStore: providerStore
                                )
                            }
                        }
                    }
                }

                Divider()

                Button {
                    showProvidersSheet = true
                } label: {
                    Label(String(localized: "Manage AI Providers…", bundle: .module), systemImage: "slider.horizontal.3")
                }
            } label: {
                HStack(spacing: 5) {
                    AIProviderInlineIcon(source: activeIconSource, size: 15)
                    Text(assistant.activeProviderLabel)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: sizeClass == .compact ? 128 : 220, alignment: .leading)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.secondary)
                }
            }
        }

        // MARK: - Chat Content

        private var chatContent: some View {
            let session = activeSession
            let enabledSkills = skillStore.enabledSkills

            return VStack(spacing: 0) {
                if usesTabBarAccessoryComposer, !enabledSkills.isEmpty {
                    AssistantIOSPinnedSkillsStrip(assistant: assistant, enabledSkills: enabledSkills)
                        .padding(.bottom, 6)
                }

                if !hasContent {
                    emptyChatState(enabledSkills: enabledSkills)
                } else {
                    AssistantTranscriptView(
                        assistant: assistant,
                        session: session,
                        codeActions: codeActions,
                        zoomNamespace: zoomNamespace,
                        maxReadingWidth: sizeClass == .regular ? 780 : nil,
                        horizontalPadding: 16,
                        bottomInset: 28,
                        compact: false,
                        defaultExpandOperations: assistant.inlineActivityStepsEnabled,
                        onEditToComposer: { text, restored in
                            assistant.draftText = text
                            assistant.draftAttachments = restored
                            assistant.isComposerActive = true
                            focusRequestToken &+= 1
                        }
                    )
                    .assistantDisintegrationTarget(id: activeConversation.id, controller: disintegration)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .assistantDisintegrationHost(
                disintegration,
                toastAlignment: .bottom,
                toastBottomPadding: 20
            )
            .safeAreaInset(edge: .bottom, spacing: 0) {
                AssistantIOSComposerDockView(
                    assistant: assistant,
                    session: session,
                    usesTabBarAccessoryComposer: usesTabBarAccessoryComposer,
                    sizeClass: sizeClass,
                    hasModalSheet: hasActiveModalSheet,
                    externalFocusRequestToken: focusRequestToken,
                    zoomNamespace: zoomNamespace,
                    onOpenSkills: { showSkillsSheet = true },
                    leadingSettings: leadingComposerSettings,
                    extraAttachActions: extraAttachActions
                )
            }
        }

        // MARK: - Empty Chat State

        private func emptyChatState(enabledSkills: [AssistantSkill]) -> some View {
            ScrollView {
                VStack(spacing: 14) {
                    VStack(spacing: 7) {
                        AIProviderBadgeView(source: activeIconSource, badgeSize: .large)
                            .assistantPop()

                        Text(assistant.configuration.assistantName)
                            .font(.title3.weight(.bold))
                            .foregroundStyle(.primary)

                        welcomeSubtitle()

                        if let active = activeCustomProvider {
                            Button {
                                modelPickerZoomSourceID = "welcome-model-pill"
                                showModelPicker = true
                            } label: {
                                HStack(spacing: 5) {
                                    Text(active.model)
                                        .font(.caption.monospaced().weight(.medium))
                                    Image(systemName: "chevron.up.chevron.down")
                                        .font(.system(size: 9, weight: .bold))
                                }
                                .foregroundStyle(theme.accentColor)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(theme.accentFill, in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .assistantZoomTransitionSource(id: "welcome-model-pill", in: zoomNamespace)
                        } else if !providerStore.enabledProviders.isEmpty {
                            Button {
                                modelPickerZoomSourceID = "welcome-model-pill"
                                showModelPicker = true
                            } label: {
                                HStack(spacing: 5) {
                                    Text(
                                        effectiveSelection == .applePrivateCloudCompute
                                            ? String(localized: "Apple Intelligence · PCC", bundle: .module)
                                            : String(localized: "Apple Intelligence · On-Device", bundle: .module)
                                    )
                                    .font(.caption.weight(.medium))
                                    Image(systemName: "chevron.up.chevron.down")
                                        .font(.system(size: 9, weight: .bold))
                                }
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(Color.primary.opacity(0.06), in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .assistantZoomTransitionSource(id: "welcome-model-pill", in: zoomNamespace)
                        } else {
                            Text(
                                effectiveSelection == .applePrivateCloudCompute
                                    ? String(localized: "Apple Intelligence · PCC", bundle: .module)
                                    : String(localized: "Apple Intelligence · On-Device", bundle: .module)
                            )
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(Color.primary.opacity(0.06), in: Capsule())
                        }
                    }
                    .padding(.top, 6)

                    let prompts = assistant.configuration.defaultWelcomePrompts
                    if !prompts.isEmpty {
                        LazyVGrid(
                            columns: [
                                GridItem(.flexible(), spacing: 11),
                                GridItem(.flexible(), spacing: 11),
                            ],
                            spacing: 11
                        ) {
                            ForEach(Array(prompts.enumerated()), id: \.element.id) { index, sample in
                                let tint = AssistantIOSWelcomePalette.cardTints[index % AssistantIOSWelcomePalette.cardTints.count]
                                Button {
                                    AssistantHaptics.play(.lightTap, strength: assistant.hapticStrength)
                                    activeSession.send(sample.prompt)
                                } label: {
                                    VStack(alignment: .leading, spacing: 7) {
                                        HStack {
                                            Image(systemName: sample.systemImage)
                                                .font(.system(size: 16, weight: .semibold))
                                                .symbolRenderingMode(.hierarchical)
                                                .foregroundStyle(tint)
                                                .frame(width: 30, height: 30)
                                                .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                            Spacer()
                                            Image(systemName: "arrow.up.right")
                                                .font(.caption2.weight(.bold))
                                                .foregroundStyle(.tertiary)
                                        }

                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(sample.title)
                                                .font(.subheadline.weight(.semibold))
                                                .foregroundStyle(.primary)
                                                .multilineTextAlignment(.leading)
                                                .fixedSize(horizontal: false, vertical: true)
                                            Text(sample.subtitle)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .multilineTextAlignment(.leading)
                                                .fixedSize(horizontal: false, vertical: true)
                                        }
                                    }
                                    .padding(12)
                                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                                    .background(
                                        Color(uiColor: .secondarySystemGroupedBackground),
                                        in: RoundedRectangle(cornerRadius: 18, style: .continuous)
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                                            .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.05), lineWidth: 0.5)
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    HStack(spacing: 10) {
                        if !enabledSkills.isEmpty {
                            Button {
                                showSkillsSheet = true
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "wand.and.stars")
                                        .font(.caption.weight(.semibold))
                                    Text(String(localized: "Browse \(enabledSkills.count) Skills", bundle: .module))
                                        .font(.caption.weight(.semibold))
                                }
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 13)
                                .padding(.vertical, 8)
                                .background(Color(uiColor: .secondarySystemGroupedBackground), in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }

                        if assistant.conversations.count > 1 {
                            Button {
                                showHistorySheet = true
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: "clock.arrow.circlepath")
                                        .font(.caption.weight(.semibold))
                                    Text(String(localized: "History (\(assistant.conversations.count))", bundle: .module))
                                        .font(.caption.weight(.semibold))
                                }
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 13)
                                .padding(.vertical, 8)
                                .background(Color(uiColor: .secondarySystemGroupedBackground), in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    if !assistant.configuration.privacyFootnote.isEmpty {
                        Label(assistant.configuration.privacyFootnote, systemImage: "lock.shield")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                            .multilineTextAlignment(.center)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 20)
                .frame(maxWidth: sizeClass == .regular ? 720 : .infinity)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
        }

        private func flashToast(_ message: String) {
            toastTask?.cancel()
            withAnimation(.snappy) { toastMessage = message }
            toastTask = Task { @MainActor in
                try? await Task.sleep(for: .seconds(1.8))
                guard !Task.isCancelled else { return }
                withAnimation(.snappy) {
                    if toastMessage == message { toastMessage = nil }
                }
            }
        }
    }

    /// Isolated composer dock owning draft text, attachments, and focus state so
    /// keystrokes never invalidate the enclosing `AssistantIOSView` navigation stack
    /// or transcript hierarchy.
    private struct AssistantIOSComposerDockView<
        ScopeLeadingSettings: View,
        ExtraAttachActions: View
    >: View {
        @Bindable var assistant: AssistantManager
        let session: AssistantSession
        let usesTabBarAccessoryComposer: Bool
        let sizeClass: UserInterfaceSizeClass?
        let hasModalSheet: Bool
        let externalFocusRequestToken: Int
        let zoomNamespace: Namespace.ID
        let onOpenSkills: () -> Void
        let leadingSettings: () -> ScopeLeadingSettings
        let extraAttachActions: () -> ExtraAttachActions

        @State private var inputText = ""
        @State private var attachments: [AssistantAttachment] = []
        @State private var isComposerFocused = false
        @State private var localFocusToken = 0

        var body: some View {
            let showExpandedComposer = !usesTabBarAccessoryComposer
                || assistant.isComposerActive
                || !attachments.isEmpty
                || session.approvalGate.hasPendingRequest
            let enabledSkills = assistant.skillStore.enabledSkills

            Group {
                if showExpandedComposer {
                    VStack(spacing: 6) {
                        if !assistant.inlineActivityStepsEnabled {
                            AssistantIOSLiveOperationStrip(session: session)
                        }

                        if !usesTabBarAccessoryComposer,
                           !enabledSkills.isEmpty,
                           !isComposerFocused,
                           !session.approvalGate.hasPendingRequest
                        {
                            AssistantIOSPinnedSkillsStrip(assistant: assistant, enabledSkills: enabledSkills)
                                .transition(.opacity.combined(with: .move(edge: .bottom)))
                        }

                        UnifiedComposerView(
                            assistant: assistant,
                            session: session,
                            text: $inputText,
                            attachments: $attachments,
                            compact: false,
                            autoFocusOnAppear: usesTabBarAccessoryComposer && assistant.isComposerActive,
                            focusRequestToken: localFocusToken,
                            zoomNamespace: zoomNamespace,
                            onOpenSkills: onOpenSkills,
                            onTapContext: nil,
                            onDismissKeyboard: {
                                isComposerFocused = false
                                if attachments.isEmpty {
                                    assistant.isComposerActive = false
                                }
                            },
                            onFocusChanged: { focused in
                                isComposerFocused = focused
                                if !focused, assistant.isComposerActive, attachments.isEmpty, !hasModalSheet {
                                    assistant.isComposerActive = false
                                }
                            },
                            onSend: { text, attached in
                                assistant.draftText = ""
                                assistant.draftAttachments = []
                                assistant.flushDraft()
                                isComposerFocused = false
                                assistant.isComposerActive = false
                                session.send(text, attachments: attached)
                            },
                            leadingSettings: leadingSettings,
                            extraAttachActions: extraAttachActions
                        )
                        .padding(.horizontal, 14)
                        .padding(.top, 4)
                        .padding(.bottom, 10)
                    }
                    .animation(.snappy(duration: 0.2), value: isComposerFocused)
                    .frame(maxWidth: sizeClass == .regular ? 780 : .infinity)
                    .frame(maxWidth: .infinity)
                }
            }
            .onAppear {
                inputText = assistant.draftText
                attachments = assistant.draftAttachments
            }
            .onDisappear {
                assistant.draftText = inputText
                assistant.draftAttachments = attachments
                isComposerFocused = false
            }
            .onChange(of: assistant.isComposerActive) { _, active in
                if active {
                    if inputText != assistant.draftText {
                        inputText = assistant.draftText
                    }
                    if attachments != assistant.draftAttachments {
                        attachments = assistant.draftAttachments
                    }
                    if !isComposerFocused {
                        localFocusToken &+= 1
                    }
                }
            }
            .onChange(of: externalFocusRequestToken) { _, _ in
                inputText = assistant.draftText
                attachments = assistant.draftAttachments
                localFocusToken &+= 1
            }
            .onChange(of: assistant.activeConversationID) { _, _ in
                inputText = assistant.draftText
                attachments = assistant.draftAttachments
            }
            .onChange(of: inputText) { _, next in
                if assistant.draftText != next {
                    assistant.draftText = next
                }
            }
            .onChange(of: attachments) { _, next in
                if assistant.draftAttachments != next {
                    assistant.draftAttachments = next
                }
            }
        }
    }

    private struct AssistantIOSPinnedSkillsStrip: View {
        @Environment(\.assistantTheme) private var theme
        let assistant: AssistantManager
        let enabledSkills: [AssistantSkill]

        var body: some View {
            let pinnedIDs = assistant.pinnedSkillIDs
            let skillStore = assistant.skillStore
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 7) {
                    ForEach(enabledSkills) { skill in
                        let pinned = pinnedIDs.contains(skill.id)
                        let catIcon = skillStore.categoryDescriptor(for: skill.category).systemImage
                        Button {
                            withAnimation(.snappy(duration: 0.2)) {
                                assistant.togglePinnedSkill(skill.id)
                            }
                        } label: {
                            Label(skill.name, systemImage: pinned ? "checkmark.circle.fill" : catIcon)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(pinned ? theme.accentColor : .secondary)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(
                                    pinned
                                        ? theme.accentFill
                                        : Color(uiColor: .secondarySystemGroupedBackground),
                                    in: Capsule()
                                )
                                .overlay(
                                    Capsule()
                                        .strokeBorder(
                                            pinned ? theme.accentColor.opacity(0.3) : Color.primary.opacity(0.05),
                                            lineWidth: 0.5
                                        )
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 4)
            }
        }
    }

    public extension AssistantIOSView
        where ScopeLeadingSettings == EmptyView,
        ExtraAttachActions == EmptyView,
        WelcomeSubtitle == EmptyView
    {
        init(
            assistant: AssistantManager,
            codeActions: AssistantMarkdownCodeActions = AssistantMarkdownCodeActions()
        ) {
            self.init(
                assistant: assistant,
                codeActions: codeActions,
                leadingComposerSettings: { EmptyView() },
                extraAttachActions: { EmptyView() },
                welcomeSubtitle: { EmptyView() }
            )
        }
    }

#endif
