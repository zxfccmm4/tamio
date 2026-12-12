//
//  AssistantIOSProvidersView.swift
//  AssistantUI
//
//  Apple-native iOS/iPadOS UI for managing AI providers (with vector brand
//  icons, Quick Add brand gallery, custom icon picker, always-visible API Key
//  field with show/hide toggle), vendor-grouped searchable model picker, and
//  Skills (SKILL.md) management and runbook inspection.
//

import AssistantKit
import SwiftUI
import UniformTypeIdentifiers

#if os(iOS)
    import UIKit

    // MARK: - Provider & Preferences List

    public struct AssistantIOSProvidersView: View {
        @Environment(\.dismiss) private var dismiss
        @Environment(\.assistantTheme) private var theme
        @Bindable var assistant: AssistantManager
        public var showsDoneButton: Bool

        private struct AddSheetContext: Identifiable {
            let id = UUID()
            let initialKind: AIProviderKind
            let zoomSourceID: String?
        }

        private struct EditSheetContext: Identifiable {
            let id = UUID()
            let provider: AIProviderConfig
            let zoomSourceID: String?
        }

        @State private var addSheetContext: AddSheetContext?
        @State private var showPresetGallerySheet = false
        @State private var presetSheetZoomSourceID: String?
        private struct MCPEditorContext: Identifiable {
            let id = UUID()
            let server: AssistantMCPServerConfig?
        }

        @State private var editSheetContext: EditSheetContext?
        @State private var providerPendingDelete: AIProviderConfig?
        @State private var showConfigExchangeSheet = false
        @State private var mcpEditorContext: MCPEditorContext?
        @State private var showTemplatesSheet = false
        @Namespace private var zoomNamespace

        public init(assistant: AssistantManager, showsDoneButton: Bool = false) {
            self.assistant = assistant
            self.showsDoneButton = showsDoneButton
        }

        private var store: AIProviderStore { assistant.providerStore }
        private var appleStatus: AppleIntelligenceStatus { store.appleIntelligenceStatus }
        private var appleReady: Bool { store.isAppleIntelligenceReady }
        private var pccStatus: ApplePrivateCloudComputeStatus { store.privateCloudComputeStatus }
        private var pccReady: Bool { store.isPrivateCloudComputeReady }

        private var effectiveSelection: AIActiveSelection {
            store.effectiveSelection(appleIntelligenceAvailable: appleReady, pccAvailable: pccReady)
        }

        private var activeCustomProvider: AIProviderConfig? {
            if case let .custom(id) = effectiveSelection {
                return store.provider(id: id)
            }
            return nil
        }

        public var body: some View {
            let appleAvailable = appleReady || pccReady

            List {
                activeOverviewSection
                if appleAvailable {
                    appleIntelligenceSection
                    if !store.providers.isEmpty {
                        configuredProvidersSection
                    }
                } else {
                    if !store.providers.isEmpty {
                        configuredProvidersSection
                    }
                }
                quickAddSection
                if !appleAvailable {
                    appleIntelligenceSection
                }
                mcpServersSection
                preferencesSection
            }
            .listStyle(.insetGrouped)
            .tint(theme.accentColor)
            .assistantHapticStrength(assistant.hapticStrength)
            .navigationTitle(String(localized: "AI Providers", bundle: .module))
            .navigationBarTitleDisplayMode(.inline)
            .task {
                await store.refreshAppleIntelligenceAvailability()
            }
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        presetSheetZoomSourceID = nil
                        showPresetGallerySheet = true
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel(String(localized: "Add AI Provider", bundle: .module))
                }
                if showsDoneButton {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(String(localized: "Done", bundle: .module)) { dismiss() }
                    }
                }
            }
            .sheet(isPresented: $showPresetGallerySheet, onDismiss: { presetSheetZoomSourceID = nil }) {
                AssistantIOSProviderPresetPickerSheet(store: store)
                    .assistantZoomTransitionDestination(
                        id: presetSheetZoomSourceID ?? "quick-add-all",
                        in: presetSheetZoomSourceID != nil ? zoomNamespace : nil
                    )
            }
            .sheet(item: $addSheetContext) { ctx in
                AssistantIOSProviderEditorView(store: store, existing: nil, initialKind: ctx.initialKind)
                    .assistantZoomTransitionDestination(
                        id: ctx.zoomSourceID ?? ctx.initialKind.id,
                        in: ctx.zoomSourceID != nil ? zoomNamespace : nil
                    )
            }
            .sheet(item: $editSheetContext) { ctx in
                AssistantIOSProviderEditorView(store: store, existing: ctx.provider)
                    .assistantZoomTransitionDestination(
                        id: ctx.zoomSourceID ?? ctx.provider.id,
                        in: ctx.zoomSourceID != nil ? zoomNamespace : nil
                    )
            }
            .sheet(isPresented: $showConfigExchangeSheet) {
                AssistantConfigExchangeSheet(assistant: assistant)
            }
            .sheet(item: $mcpEditorContext) { ctx in
                AssistantMCPServerEditorSheet(
                    mcpService: assistant.mcpService,
                    existing: ctx.server
                )
            }
            .sheet(isPresented: $showTemplatesSheet) {
                AssistantChatTemplatesSheet(assistant: assistant)
            }
            .alert(
                String(localized: "Delete AI Provider?", bundle: .module),
                isPresented: Binding(
                    get: { providerPendingDelete != nil },
                    set: { if !$0 { providerPendingDelete = nil } }
                )
            ) {
                if let target = providerPendingDelete {
                    Button(String(localized: "Delete", bundle: .module), role: .destructive) {
                        store.deleteProvider(id: target.id)
                        providerPendingDelete = nil
                    }
                }
                Button(String(localized: "Cancel", bundle: .module), role: .cancel) {
                    providerPendingDelete = nil
                }
            } message: {
                if let target = providerPendingDelete {
                    Text(String(localized: "This will also remove the saved API key for \(target.name) from Keychain.", bundle: .module))
                }
            }
        }

        // MARK: Active Overview

        private var activeOverviewSection: some View {
            Section {
                HStack(spacing: 14) {
                    AIProviderBadgeView(
                        source: AIProviderIconSource.from(selection: effectiveSelection, store: store),
                        badgeSize: .large,
                        isDimmed: activeCustomProvider == nil && !appleReady && !pccReady
                    )

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(String(localized: "Active", bundle: .module))
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(theme.accentSolid, in: Capsule())

                            if let custom = activeCustomProvider {
                                Text(custom.resolvedWireFormat.displayBadgeText)
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.primary.opacity(0.06), in: Capsule())
                            }
                        }

                        Text(store.activeDisplayName(appleIntelligenceAvailable: appleReady))
                            .font(.headline)

                        if let custom = activeCustomProvider {
                            Text(custom.model.isEmpty ? "—" : custom.model)
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            if !store.hasCredential(for: custom) {
                                Label(String(localized: "API Key required", bundle: .module), systemImage: "exclamationmark.triangle.fill")
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(.orange)
                            }
                        } else if effectiveSelection == .applePrivateCloudCompute {
                            Text(pccStatus.localizedDescription)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        } else {
                            Text(appleStatus.localizedDescription)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }

                    Spacer(minLength: 4)

                    if let custom = activeCustomProvider {
                        Button(String(localized: "Edit", bundle: .module)) {
                            editSheetContext = EditSheetContext(
                                provider: custom,
                                zoomSourceID: "active-hero-\(custom.id)"
                            )
                        }
                        .font(.caption.weight(.semibold))
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
                .padding(.vertical, 4)
                .assistantZoomTransitionSource(
                    id: activeCustomProvider.map { "active-hero-\($0.id)" } ?? "active-hero-none",
                    in: activeCustomProvider != nil ? zoomNamespace : nil
                )
            }
        }

        // MARK: Built-In Apple Intelligence (On-Device & PCC)

        private var appleIntelligenceSection: some View {
            Section {
                Button {
                    if appleReady {
                        AssistantHaptics.play(.selection, strength: assistant.hapticStrength)
                        store.selectActive(.appleIntelligence)
                    }
                } label: {
                    HStack(spacing: 12) {
                        AIProviderBadgeView(source: .appleIntelligence, badgeSize: .regular, isDimmed: !appleReady)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(String(localized: "Apple Intelligence (On-Device)", bundle: .module))
                                .font(.body.weight(.medium))
                                .foregroundStyle(appleReady ? .primary : .secondary)
                            Text(appleStatus.localizedDescription)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer()
                        if effectiveSelection == .appleIntelligence, appleReady {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(theme.accentColor)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!appleReady)

                Button {
                    if pccReady {
                        AssistantHaptics.play(.selection, strength: assistant.hapticStrength)
                        store.selectActive(.applePrivateCloudCompute)
                    }
                } label: {
                    HStack(spacing: 12) {
                        AssistantIOSFeatureBadge(systemImage: "cloud.fill", tint: .indigo, size: 32)
                            .opacity(pccReady ? 1 : 0.45)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(String(localized: "Apple Intelligence (PCC)", bundle: .module))
                                .font(.body.weight(.medium))
                                .foregroundStyle(pccReady ? .primary : .secondary)
                            Text(pccStatus.localizedDescription)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer()
                        if effectiveSelection == .applePrivateCloudCompute, pccReady {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(theme.accentColor)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!pccReady)

                Toggle(isOn: Binding(
                    get: { store.privateCloudComputeEnabled },
                    set: { store.privateCloudComputeEnabled = $0 }
                )) {
                    HStack(spacing: 12) {
                        AssistantIOSFeatureBadge(systemImage: "lock.icloud.fill", tint: .blue, size: 28)
                        Text(String(localized: "Enable Private Cloud Compute", bundle: .module))
                    }
                }
            } header: {
                Text(String(localized: "Apple Intelligence", bundle: .module))
            } footer: {
                Text(String(localized: "Private Cloud Compute runs larger Apple Intelligence models on Apple Silicon servers with verifiable privacy (requires iOS 27+ and entitlement).", bundle: .module))
            }
        }

        // MARK: Configured Providers

        private var configuredProvidersSection: some View {
            Section {
                ForEach(store.providers) { provider in
                    let isActive = effectiveSelection == .custom(providerId: provider.id)
                    let host = URL(string: provider.resolvedBaseURL)?.host()
                    HStack(spacing: 10) {
                        Button {
                            if provider.isEnabled {
                                AssistantHaptics.play(.selection, strength: assistant.hapticStrength)
                                store.selectActive(.custom(providerId: provider.id))
                            }
                        } label: {
                            HStack(spacing: 12) {
                                AIProviderBadgeView(config: provider, badgeSize: .regular, isDimmed: !provider.isEnabled)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(provider.name)
                                        .font(.body.weight(.medium))
                                        .foregroundStyle(provider.isEnabled ? .primary : .secondary)
                                    let shortModel = AIModelDisplayInfo.shortName(for: provider.model)
                                    let modelCount = provider.mergedModels.count
                                    Text([
                                        shortModel,
                                        modelCount > 1
                                            ? String(localized: "\(modelCount) models", bundle: .module)
                                            : host,
                                    ].compactMap(\.self).filter { !$0.isEmpty }.joined(separator: " · "))
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                    if !store.hasCredential(for: provider) {
                                        Label(String(localized: "API Key required", bundle: .module), systemImage: "exclamationmark.triangle.fill")
                                            .font(.caption2)
                                            .foregroundStyle(.orange)
                                    }
                                }
                                Spacer()
                                if isActive {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(theme.accentColor)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        Button {
                            editSheetContext = EditSheetContext(
                                provider: provider,
                                zoomSourceID: "provider-card-\(provider.id)"
                            )
                        } label: {
                            Image(systemName: "slider.horizontal.3")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .padding(6)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(String(localized: "Edit", bundle: .module))
                    }
                    .assistantZoomTransitionSource(
                        id: "provider-card-\(provider.id)",
                        in: zoomNamespace
                    )
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        // Deletion waits for confirmation; omit `role: .destructive` so UIKit
                        // does not trigger a conflicting UICollectionView row removal.
                        Button(String(localized: "Delete", bundle: .module)) {
                            providerPendingDelete = provider
                        }
                        .tint(.red)
                        Button(String(localized: "Edit", bundle: .module)) {
                            editSheetContext = EditSheetContext(provider: provider, zoomSourceID: nil)
                        }
                        .tint(.blue)
                    }
                }
            } header: {
                Text(String(localized: "Configured Providers", bundle: .module))
            }
        }

        // MARK: Quick Add Strip

        private static let featuredQuickAddKinds: [AIProviderKind] = [.openAI, .anthropic, .gemini]

        private var quickAddSection: some View {
            Section {
                HStack(spacing: 10) {
                    ForEach(Self.featuredQuickAddKinds) { kind in
                        Button {
                            addSheetContext = AddSheetContext(initialKind: kind, zoomSourceID: kind.id)
                        } label: {
                            VStack(spacing: 7) {
                                AIProviderBadgeView(kind: kind, badgeSize: .regular)
                                Text(kind == .anthropic ? "Claude" : (kind == .gemini ? "Gemini" : kind.displayName))
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .padding(.horizontal, 6)
                            .background(
                                Color(uiColor: .secondarySystemGroupedBackground),
                                in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                            )
                        }
                        .buttonStyle(.plain)
                        .assistantZoomTransitionSource(id: kind.id, in: zoomNamespace)
                    }

                    Button {
                        presetSheetZoomSourceID = "quick-add-all"
                        showPresetGallerySheet = true
                    } label: {
                        VStack(spacing: 7) {
                            AIProviderBadgeView(source: .symbol("ellipsis.circle.fill", tint: .accent), badgeSize: .regular)
                            Text(String(localized: "All (\(AIProviderKind.allCases.count))", bundle: .module))
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(theme.accentColor)
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .padding(.horizontal, 6)
                        .background(
                            theme.accentFill,
                            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                        )
                    }
                    .buttonStyle(.plain)
                    .assistantZoomTransitionSource(id: "quick-add-all", in: zoomNamespace)
                }
                .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                .listRowBackground(Color.clear)
            } header: {
                Text(String(localized: "Quick Add Provider", bundle: .module))
            }
        }

        // MARK: MCP Servers

        private var mcpServersSection: some View {
            Section {
                if assistant.mcpService.servers.isEmpty {
                    Text(String(localized: "No MCP servers configured yet.", bundle: .module))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(assistant.mcpService.servers) { server in
                        HStack(spacing: 10) {
                            Button {
                                mcpEditorContext = MCPEditorContext(server: server)
                            } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        Text(server.name)
                                            .font(.body.weight(.medium))
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                        Text(server.transport.shortBadgeText)
                                            .font(.caption2.weight(.medium))
                                            .foregroundStyle(.secondary)
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1)
                                            .background(Color.primary.opacity(0.06), in: Capsule())
                                        let count = assistant.mcpService.discoveredTools[server.id]?.count ?? 0
                                        if count > 0 {
                                            Text(String(localized: "\(count) tools", bundle: .module))
                                                .font(.caption2.weight(.medium))
                                                .foregroundStyle(theme.accentColor)
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 1.5)
                                                .background(theme.accentFill, in: Capsule())
                                        }
                                    }
                                    Text(server.endpointURL)
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    if let err = assistant.mcpService.lastErrors[server.id] {
                                        Text(err)
                                            .font(.caption2)
                                            .foregroundStyle(.red)
                                            .lineLimit(2)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            Toggle(
                                "",
                                isOn: Binding(
                                    get: { server.isEnabled },
                                    set: { _ in assistant.mcpService.toggleEnabled(id: server.id) }
                                )
                            )
                            .labelsHidden()
                        }
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                assistant.mcpService.delete(id: server.id)
                            } label: {
                                Label(String(localized: "Delete", bundle: .module), systemImage: "trash")
                            }
                            Button {
                                Task { await assistant.mcpService.refreshTools(for: server.id) }
                            } label: {
                                Label(String(localized: "Refresh", bundle: .module), systemImage: "arrow.clockwise")
                            }
                            .tint(.blue)
                        }
                    }
                }

                Button {
                    mcpEditorContext = MCPEditorContext(server: nil)
                } label: {
                    Label(String(localized: "Add MCP Server", bundle: .module), systemImage: "plus.circle")
                }

                if !assistant.mcpService.servers.isEmpty {
                    Button {
                        Task { await assistant.mcpService.refreshAllEnabledServers() }
                    } label: {
                        Label(String(localized: "Refresh MCP Tools", bundle: .module), systemImage: "arrow.clockwise")
                    }
                }
            } header: {
                Text(String(localized: "MCP Servers", bundle: .module))
            } footer: {
                Text(String(localized: "Connect external Model Context Protocol servers over HTTP/SSE to extend Agent tools.", bundle: .module))
            }
        }

        // MARK: Memory & Context Preferences

        private var preferencesSection: some View {
            Section {
                Toggle(String(localized: "Cross-Session Memory", bundle: .module), isOn: $assistant.crossSessionMemoryEnabled)
                Toggle(String(localized: "Auto-Compact Long Chats", bundle: .module), isOn: $assistant.autoCompactContextEnabled)
                Toggle(String(localized: "Show Steps Inline", bundle: .module), isOn: $assistant.inlineActivityStepsEnabled)
                Toggle(String(localized: "Paste Large Text as File", bundle: .module), isOn: $assistant.pasteLargeTextAsAttachment)
                Toggle(String(localized: "Runtime System Prompt", bundle: .module), isOn: $assistant.includeDynamicSystemInfo)

                Picker(String(localized: "Context Budget", bundle: .module), selection: $assistant.contextTokenBudget) {
                    ForEach(assistant.configuration.contextTokenBudgetPresets, id: \.self) { budget in
                        Text("\(budget / 1000)K").tag(budget)
                    }
                }

                Toggle(
                    String(localized: "Haptic Feedback", bundle: .module),
                    isOn: Binding(
                        get: { assistant.hapticsEnabled },
                        set: { enabled in
                            assistant.hapticsEnabled = enabled
                            if enabled {
                                AssistantHaptics.play(.preview, strength: assistant.hapticStrength)
                            }
                        }
                    )
                )

                if assistant.hapticsEnabled {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(String(localized: "Haptic Strength", bundle: .module))
                            .font(.subheadline)
                        Picker(
                            String(localized: "Haptic Strength", bundle: .module),
                            selection: Binding(
                                get: { assistant.hapticStrength },
                                set: { next in
                                    assistant.hapticStrength = next
                                    AssistantHaptics.play(.preview, strength: next)
                                }
                            )
                        ) {
                            ForEach(AssistantHapticStrength.activeCases) { level in
                                Text(level.localizedTitle).tag(level)
                            }
                        }
                        .pickerStyle(.segmented)
                    }
                    .padding(.vertical, 2)
                }

                Button {
                    showTemplatesSheet = true
                } label: {
                    Label(String(localized: "Chat Templates…", bundle: .module), systemImage: "doc.text.magnifyingglass")
                }

                Button {
                    showConfigExchangeSheet = true
                } label: {
                    Label(String(localized: "Import / Export Configuration…", bundle: .module), systemImage: "arrow.up.arrow.down.circle")
                }
            } header: {
                Text(String(localized: "Memory & Context", bundle: .module))
            } footer: {
                if !assistant.configuration.privacyFootnote.isEmpty {
                    Text(assistant.configuration.privacyFootnote)
                }
            }
        }
    }

    struct AssistantIOSFeatureBadge: View {
        let systemImage: String
        let tint: Color
        var size: CGFloat = 32

        var body: some View {
            ZStack {
                RoundedRectangle(cornerRadius: round(size * 0.28), style: .continuous)
                    .fill(tint.opacity(0.14))
                Image(systemName: systemImage)
                    .font(.system(size: round(size * 0.48), weight: .semibold))
                    .foregroundStyle(tint)
            }
            .frame(width: size, height: size)
        }
    }

#endif
