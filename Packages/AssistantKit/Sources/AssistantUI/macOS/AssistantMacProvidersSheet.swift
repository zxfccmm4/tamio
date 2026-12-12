//
//  AssistantMacProvidersSheet.swift
//  AssistantUI
//
//  Apple-native macOS NavigationSplitView + grouped Form sheet for configuring
//  Apple Intelligence (On-Device & PCC), two-step remote AI provider setup
//  (one-screen categorized 2-column preset gallery -> streamlined native Form
//  with live endpoint preview & embedded searchable/pinnable model list), and
//  Assistant preferences + MCP servers.
//

import AssistantKit
import SwiftUI

#if os(macOS)

    public struct AssistantMacProvidersSheet: View {
        @Environment(\.dismiss) var dismiss
        @Environment(\.assistantTheme) var theme
        @Bindable var assistant: AssistantManager

        enum Selection: Hashable {
            case appleIntelligence
            case provider(String)
            case addNew
            case preferences
        }

        enum AddStep: Equatable {
            case choosePreset
            case configure
        }

        struct ExchangeSheetContext: Identifiable {
            let id = UUID()
            let mode: AssistantConfigExchangeSheet.Mode
            let scopedProviderID: String?
        }

        @State var selection: Selection? = .appleIntelligence
        @State var addStep: AddStep = .choosePreset
        @State var presetSearch = ""
        @State var loadedProviderID: String?

        @State var kind: AIProviderKind = .anthropic
        @State var name = ""
        @State var baseURL = ""
        @State var appendV1Suffix = true
        @State var wireFormatOverride: AIWireFormat?
        @State var model = ""
        @State var apiKey = ""
        @State var showAPIKey = false
        @State var customUserAgent = ""
        @State var customIcon: AIProviderCustomIcon?
        @State var headerRows: [AIProviderHeaderRow] = []
        @State var additionalBodyJSON = ""
        @State var temperatureText = ""
        @State var maxOutputTokensText = ""
        @State var preservedCapabilitiesOverride: AssistantModelCapabilities?
        @State var preservedCustomBackendID: String?
        @State var isEnabled = true
        @State var discoveredModels: [String] = []
        @State var pinnedModels: [String] = []
        @State var advancedExpanded = false

        @State var modelSearch = ""
        @State var modelFilter: AIModelFilter = .all
        @State var selectedVendorKey: String?

        struct MCPEditorContext: Identifiable {
            let id = UUID()
            let server: AssistantMCPServerConfig?
        }

        @State var showIconPicker = false
        @State var exchangeContext: ExchangeSheetContext?
        @State var mcpEditorContext: MCPEditorContext?
        @State var showTemplatesSheet = false
        @State var isTesting = false
        @State var isFetchingModels = false
        @State var testResult: AIProviderTestResult?
        @State var fetchMessage: String?
        @State var fetchError: String?
        @State var saveError: String?
        @State var apiKeyTask: Task<Void, Never>?
        @State var connectionTestTask: Task<Void, Never>?
        @State var fetchModelsTask: Task<Void, Never>?

        @State var newMCPName = ""
        @State var newMCPEndpoint = ""

        public init(assistant: AssistantManager) {
            self.assistant = assistant
        }

        var store: AIProviderStore { assistant.providerStore }
        var appleStatus: AppleIntelligenceStatus { store.appleIntelligenceStatus }
        var pccStatus: ApplePrivateCloudComputeStatus { store.privateCloudComputeStatus }

        var editingProviderID: String? {
            if case let .provider(id) = selection { return id }
            return nil
        }

        var editingExistingProvider: AIProviderConfig? {
            editingProviderID.flatMap { store.provider(id: $0) }
        }

        var isInEditorForm: Bool {
            switch selection {
            case .provider:
                editingExistingProvider != nil
            case .addNew:
                addStep == .configure
            default:
                false
            }
        }

        var resolvedWireFormat: AIWireFormat {
            wireFormatOverride ?? kind.wireFormat
        }

        var resolvedEndpointPreview: String {
            let effectiveBase = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            let candidate = effectiveBase.isEmpty ? kind.defaultBaseURL : effectiveBase
            return AIURLBuilder.endpointURL(
                baseURL: candidate,
                appendV1: appendV1Suffix,
                path: resolvedWireFormat.chatEndpointPath
            )?.absoluteString ?? AIURLBuilder.normalizedBaseURL(candidate, appendV1: appendV1Suffix)
        }

        var baseModelIDs: [String] {
            discoveredModels.isEmpty ? kind.recommendedModels : discoveredModels
        }

        var hasActiveModelFilter: Bool {
            modelFilter != .all || selectedVendorKey != nil
        }

        var additionalBodyParseResult: Result<[String: AssistantJSONValue], AIProviderBodyFieldsJSONCodec.ParseError> {
            AIProviderBodyFieldsJSONCodec.parse(additionalBodyJSON)
        }

        var canSave: Bool {
            let bodyValid = if case .success = additionalBodyParseResult { true } else { false }
            return !baseURL.allSatisfy(\.isWhitespace)
                && !model.allSatisfy(\.isWhitespace)
                && bodyValid
        }

        var draftConfig: AIProviderConfig {
            let trimmedUA = customUserAgent.trimmingCharacters(in: .whitespacesAndNewlines)
            let parsedBodyFields: [String: AssistantJSONValue] = switch additionalBodyParseResult {
            case let .success(fields): fields
            case .failure: [:]
            }
            let resolvedOverride: AIWireFormat? = (wireFormatOverride == kind.wireFormat) ? nil : wireFormatOverride
            return AIProviderConfig(
                id: editingProviderID ?? UUID().uuidString,
                name: name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? kind.displayName : name,
                kind: kind,
                baseURL: baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? kind.defaultBaseURL : baseURL,
                appendV1Suffix: appendV1Suffix,
                model: model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? kind.defaultModel : model,
                availableModels: discoveredModels.isEmpty ? kind.recommendedModels : discoveredModels,
                pinnedModels: pinnedModels,
                customUserAgent: trimmedUA.isEmpty ? nil : trimmedUA,
                customIcon: customIcon,
                wireFormatOverride: resolvedOverride,
                customHeaders: AIProviderHeaderRow.toDictionary(headerRows),
                additionalBodyFields: parsedBodyFields,
                capabilitiesOverride: preservedCapabilitiesOverride,
                temperature: AIProviderBodyFieldsJSONCodec.parseOptionalDouble(temperatureText, clampedTo: 0.0 ... 2.0),
                maxOutputTokens: AIProviderBodyFieldsJSONCodec.parseOptionalPositiveInt(maxOutputTokensText),
                customBackendID: preservedCustomBackendID,
                isEnabled: isEnabled,
                createdAt: editingExistingProvider?.createdAt ?? Date()
            )
        }

        public var body: some View {
            VStack(spacing: 0) {
                NavigationSplitView {
                    sidebar
                        .navigationSplitViewColumnWidth(min: 230, ideal: 248, max: 272)
                } detail: {
                    detailPane
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .navigationSplitViewStyle(.balanced)
                .toolbar(removing: .sidebarToggle)

                Divider()

                unifiedBottomBar
            }
            .frame(width: 840, height: 690)
            .tint(theme.accentColor)
            .assistantHapticStrength(assistant.hapticStrength)
            .onAppear {
                selectInitialItem()
            }
            .onDisappear {
                cancelEditorTasks()
            }
            .task {
                await store.refreshAppleIntelligenceAvailability()
            }
            .onChange(of: selection) { _, next in
                guard let next else { return }
                switch next {
                case let .provider(id):
                    if loadedProviderID != id, let provider = store.provider(id: id) {
                        loadForEditing(provider)
                    }
                case .addNew:
                    cancelEditorTasks()
                    loadedProviderID = nil
                    addStep = .choosePreset
                    presetSearch = ""
                    resetModelFilters()
                case .appleIntelligence, .preferences:
                    cancelEditorTasks()
                    loadedProviderID = nil
                }
            }
            .sheet(isPresented: $showIconPicker) {
                AIProviderIconPickerSheet(kind: kind, customIcon: $customIcon)
            }
            .sheet(item: $exchangeContext) { ctx in
                AssistantConfigExchangeSheet(
                    assistant: assistant,
                    initialMode: ctx.mode,
                    scopedProviderID: ctx.scopedProviderID
                )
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
                String(localized: "Error", bundle: .module),
                isPresented: Binding(get: { saveError != nil }, set: { if !$0 { saveError = nil } })
            ) {
                Button(String(localized: "OK", bundle: .module), role: .cancel) {}
            } message: {
                Text(saveError ?? "")
            }
        }

        // MARK: - Unified Sheet Bottom Bar

        private var unifiedBottomBar: some View {
            HStack(spacing: 10) {
                Button {
                    selection = .addNew
                    addStep = .choosePreset
                    presetSearch = ""
                } label: {
                    Label(String(localized: "Add Provider", bundle: .module), systemImage: "plus")
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)

                if !assistant.configuration.privacyFootnote.isEmpty {
                    Text(assistant.configuration.privacyFootnote)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .padding(.leading, 4)
                }

                Spacer(minLength: 10)

                if isInEditorForm {
                    Button(String(localized: "Done", bundle: .module)) {
                        dismiss()
                    }
                    .buttonStyle(.bordered)

                    Button(editingExistingProvider == nil
                        ? String(localized: "Add Provider", bundle: .module)
                        : String(localized: "Save", bundle: .module))
                    {
                        _ = saveProvider(existing: editingExistingProvider)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!canSave)
                } else {
                    Button(String(localized: "Done", bundle: .module)) {
                        dismiss()
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(.bar)
        }

        // MARK: - Native Sidebar

        private var sidebar: some View {
            List(selection: $selection) {
                Section(String(localized: "On-Device", bundle: .module)) {
                    sidebarRow(
                        title: String(localized: "Apple Intelligence", bundle: .module),
                        subtitle: appleStatus == .available
                            ? String(localized: "Ready", bundle: .module)
                            : String(localized: "Unavailable", bundle: .module),
                        source: .appleIntelligence,
                        count: nil,
                        statusColor: (store.activeSelection == .appleIntelligence || store.activeSelection == .applePrivateCloudCompute)
                            ? AssistantTheme.successColor
                            : nil,
                        isDimmed: false
                    )
                    .tag(Selection.appleIntelligence)
                }

                Section(String(localized: "Remote Providers", bundle: .module)) {
                    if store.providers.isEmpty {
                        Text(String(localized: "No remote providers configured yet.", bundle: .module))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(store.providers) { provider in
                            let isActive = store.activeSelection == .custom(providerId: provider.id)
                            let missingKey = !store.hasCredential(for: provider)
                            let dotColor: Color? = isActive
                                ? AssistantTheme.successColor
                                : (missingKey ? .orange : nil)

                            sidebarRow(
                                title: provider.name,
                                subtitle: provider.model,
                                source: .from(provider: provider),
                                count: provider.mergedModels.count,
                                statusColor: dotColor,
                                isDimmed: !provider.isEnabled
                            )
                            .tag(Selection.provider(provider.id))
                            .contextMenu {
                                if !isActive, provider.isEnabled {
                                    Button(String(localized: "Set Active", bundle: .module)) {
                                        store.selectActive(.custom(providerId: provider.id))
                                    }
                                }
                                Button(String(localized: "Refresh Models", bundle: .module)) {
                                    Task {
                                        _ = try? await store.fetchModels(for: provider)
                                        if editingProviderID == provider.id,
                                           let updated = store.provider(id: provider.id)
                                        {
                                            discoveredModels = updated.availableModels
                                        }
                                    }
                                }
                                Divider()
                                Button(String(localized: "Delete Provider", bundle: .module), role: .destructive) {
                                    store.deleteProvider(id: provider.id)
                                    selectInitialItem()
                                }
                            }
                        }
                    }
                }

                Section(String(localized: "General", bundle: .module)) {
                    HStack(spacing: 9) {
                        AIProviderBadgeView(
                            source: .symbol("slider.horizontal.3", tint: .neutral),
                            badgeSize: .compact
                        )
                        Text(String(localized: "Assistant Preferences", bundle: .module))
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, 2)
                    .tag(Selection.preferences)
                }
            }
            .listStyle(.sidebar)
        }

        private func sidebarRow(
            title: String,
            subtitle: String,
            source: AIProviderIconSource,
            count: Int?,
            statusColor: Color?,
            isDimmed: Bool
        ) -> some View {
            HStack(spacing: 9) {
                AIProviderBadgeView(source: source, badgeSize: .compact, isDimmed: isDimmed)

                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(isDimmed ? .secondary : .primary)
                        .lineLimit(1)
                    Text(subtitle)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                if let count, count > 0 {
                    Text("\(count)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                if let statusColor {
                    Circle()
                        .fill(statusColor)
                        .frame(width: 6.5, height: 6.5)
                }
            }
            .padding(.vertical, 2)
        }

        // MARK: - Detail Pane

        @ViewBuilder
        private var detailPane: some View {
            switch selection ?? .appleIntelligence {
            case .appleIntelligence:
                appleIntelligenceDetail
            case let .provider(id):
                if let provider = store.provider(id: id) {
                    providerEditorDetail(existing: provider)
                } else {
                    addProviderDetail
                }
            case .addNew:
                addProviderDetail
            case .preferences:
                preferencesDetail
            }
        }

        // MARK: - Apple Intelligence Detail

        private var appleIntelligenceDetail: some View {
            Form {
                Section {
                    HStack(spacing: 14) {
                        AIProviderBadgeView(source: .appleIntelligence, badgeSize: .large)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(String(localized: "Apple Intelligence", bundle: .module))
                                .font(.title3.weight(.semibold))
                            Text(String(localized: "Private, zero-configuration local inference powered by Apple Foundation Models.", bundle: .module))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                }

                Section(String(localized: "On-Device", bundle: .module)) {
                    HStack(alignment: .center, spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(String(localized: "Apple Intelligence (On-Device)", bundle: .module))
                                .fontWeight(.medium)
                            Text(appleStatus.localizedDescription)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if store.activeSelection == .appleIntelligence {
                            activeBadge
                        } else {
                            Button(String(localized: "Use On-Device", bundle: .module)) {
                                store.selectActive(.appleIntelligence)
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(appleStatus != .available)
                        }
                    }
                }

                Section(String(localized: "Private Cloud Compute", bundle: .module)) {
                    Toggle(String(localized: "Enable Private Cloud Compute", bundle: .module), isOn: Binding(
                        get: { store.privateCloudComputeEnabled },
                        set: { store.privateCloudComputeEnabled = $0 }
                    ))

                    HStack(alignment: .center, spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(String(localized: "Apple Intelligence (PCC)", bundle: .module))
                                .fontWeight(.medium)
                            Text(pccStatus.localizedDescription)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if store.activeSelection == .applePrivateCloudCompute {
                            activeBadge
                        } else {
                            Button(String(localized: "Use Private Cloud Compute", bundle: .module)) {
                                store.selectActive(.applePrivateCloudCompute)
                            }
                            .buttonStyle(.bordered)
                            .disabled(pccStatus != .available || !store.privateCloudComputeEnabled)
                        }
                    }
                }
            }
            .formStyle(.grouped)
        }

        // MARK: - Add Provider (Two-Step Flow)

        @ViewBuilder
        private var addProviderDetail: some View {
            switch addStep {
            case .choosePreset:
                presetGalleryStep
            case .configure:
                providerEditorDetail(existing: nil)
            }
        }

        private func filteredKinds(in category: AIProviderKind.Category) -> [AIProviderKind] {
            let base = AIProviderKind.kinds(in: category)
            let q = presetSearch.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !q.isEmpty else { return base }
            return base.filter { item in
                let keyHint = item.requiresAPIKey ? "" : "no key local free"
                let haystack = "\(item.displayName) \(item.shortDescription) \(item.protocolBadgeText) \(keyHint)".lowercased()
                return haystack.contains(q)
            }
        }

        private var presetGalleryStep: some View {
            let categorized: [(category: AIProviderKind.Category, kinds: [AIProviderKind])] = AIProviderKind.Category.allCases.compactMap { category in
                let items = filteredKinds(in: category)
                return items.isEmpty ? nil : (category, items)
            }

            return ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(alignment: .center, spacing: 12) {
                            Text(String(localized: "Add Remote Provider", bundle: .module))
                                .font(.title2.weight(.semibold))
                            Spacer(minLength: 8)
                            HStack(spacing: 6) {
                                Image(systemName: "magnifyingglass")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.secondary)
                                TextField(
                                    "",
                                    text: $presetSearch,
                                    prompt: Text(String(localized: "Search providers…", bundle: .module))
                                )
                                .labelsHidden()
                                .multilineTextAlignment(.leading)
                                .textFieldStyle(.plain)
                                .font(.system(size: 12))
                                if !presetSearch.isEmpty {
                                    Button { presetSearch = "" } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .font(.system(size: 11))
                                            .foregroundStyle(.secondary)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 6)
                            .frame(width: 204)
                            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }

                        Text(String(localized: "Choose a provider preset or configure any OpenAI-compatible or Anthropic Messages endpoint.", bundle: .module))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }

                    if categorized.isEmpty {
                        ContentUnavailableView.search(text: presetSearch)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 48)
                    } else {
                        ForEach(categorized, id: \.category.id) { group in
                            VStack(alignment: .leading, spacing: 8) {
                                Text(group.category.localizedTitle)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)

                                LazyVGrid(
                                    columns: [
                                        GridItem(.flexible(), spacing: 8),
                                        GridItem(.flexible(), spacing: 8),
                                    ],
                                    spacing: 8
                                ) {
                                    ForEach(group.kinds) { item in
                                        MacProviderPresetTile(item: item) {
                                            beginConfiguringNew(item)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
                .padding(20)
            }
            .scrollContentBackground(.hidden)
            .background(Color(nsColor: .windowBackgroundColor))
        }
    }

    private struct MacProviderPresetTile: View {
        let item: AIProviderKind
        let action: () -> Void

        @State private var isHovered = false

        var body: some View {
            Button(action: action) {
                HStack(spacing: 10) {
                    AIProviderBadgeView(kind: item, badgeSize: .compact)

                    VStack(alignment: .leading, spacing: 1.5) {
                        Text(item.displayName)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text(item.shortDescription)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 4)

                    if !item.requiresAPIKey {
                        Text(String(localized: "No API Key", bundle: .module))
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.secondary)
                    }

                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(isHovered ? Color.secondary : Color.secondary.opacity(0.45))
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 9)
                .background(
                    isHovered
                        ? Color.primary.opacity(0.08)
                        : Color(nsColor: .controlBackgroundColor),
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.primary.opacity(isHovered ? 0.16 : 0.08), lineWidth: 0.5)
                )
                .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .buttonStyle(.plain)
            .onHover { hovering in
                isHovered = hovering
            }
        }
    }

    struct MacEmbeddedModelRow: View {
        @Environment(\.assistantTheme) private var theme
        let info: AIModelDisplayInfo
        let showsVendorAvatar: Bool
        let isSelected: Bool
        let onSelect: () -> Void
        let onTogglePin: () -> Void

        @State private var isHovered = false

        var body: some View {
            Button(action: onSelect) {
                AIModelRowContent(
                    info: info,
                    showsVendorAvatar: showsVendorAvatar,
                    isSelected: isSelected,
                    isHovered: isHovered,
                    onTogglePin: onTogglePin
                )
                .equatable()
                .padding(.horizontal, 6)
                .padding(.vertical, 5)
                .background(
                    isSelected
                        ? theme.accentFill
                        : (isHovered ? Color.primary.opacity(0.055) : Color.clear),
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                )
            }
            .buttonStyle(.plain)
            .onHover { hovering in
                isHovered = hovering
            }
        }
    }
#endif
