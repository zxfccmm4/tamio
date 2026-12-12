//
//  AssistantMacProviderEditorDetail.swift
//  AssistantUI
//
//  macOS provider configuration form (add step 2 & edit existing) and async actions.
//

import AssistantKit
import SwiftUI

#if os(macOS)

    extension AssistantMacProvidersSheet {
        // MARK: - Provider Editor (Add Step 2 & Edit Existing)

        func providerEditorDetail(existing: AIProviderConfig?) -> some View {
            let isActive = existing.map { store.activeSelection == .custom(providerId: $0.id) } ?? false

            return Form {
                // Identity Header Section
                Section {
                    HStack(spacing: 12) {
                        Button {
                            showIconPicker = true
                        } label: {
                            ZStack(alignment: .bottomTrailing) {
                                AIProviderBadgeView(
                                    source: AIProviderIconSource.from(kind: kind, customIcon: customIcon),
                                    badgeSize: .large
                                )
                                Image(systemName: "pencil.circle.fill")
                                    .font(.system(size: 14))
                                    .foregroundStyle(.white, theme.accentColor)
                                    .offset(x: 3, y: 3)
                            }
                        }
                        .buttonStyle(.plain)
                        .help(String(localized: "Customize Icon", bundle: .module))

                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 7) {
                                Text(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? kind.displayName : name)
                                    .font(.title3.weight(.semibold))
                                    .lineLimit(1)
                                if isActive {
                                    activeBadge
                                }
                                Text(resolvedWireFormat.displayBadgeText)
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(.secondary)
                            }
                            Text(resolvedEndpointPreview)
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }

                        Spacer()

                        if existing == nil {
                            Button {
                                withAnimation(.snappy(duration: 0.2)) {
                                    addStep = .choosePreset
                                }
                            } label: {
                                Label(String(localized: "Change", bundle: .module), systemImage: "chevron.left")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        } else {
                            if !isActive {
                                Button(String(localized: "Set Active", bundle: .module)) {
                                    if saveProvider(existing: existing) {
                                        store.selectActive(.custom(providerId: existing!.id))
                                    }
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .disabled(!isEnabled || !canSave)
                            }

                            Button {
                                exchangeContext = ExchangeSheetContext(mode: .export, scopedProviderID: existing!.id)
                            } label: {
                                Image(systemName: "square.and.arrow.up")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .help(String(localized: "Export Provider Config…", bundle: .module))

                            Button(role: .destructive) {
                                store.deleteProvider(id: existing!.id)
                                selectInitialItem()
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .help(String(localized: "Delete Provider", bundle: .module))
                        }
                    }
                    .padding(.vertical, 2)
                }

                // Connection & Credentials Section
                Section {
                    TextField(String(localized: "Display Name", bundle: .module), text: $name)

                    TextField(String(localized: "Base URL", bundle: .module), text: $baseURL)
                        .font(.body.monospaced())

                    Toggle(String(localized: "Append /v1 suffix", bundle: .module), isOn: $appendV1Suffix)

                    if kind.wireFormat != .anthropicMessages {
                        Picker(
                            String(localized: "API Format", bundle: .module),
                            selection: Binding(
                                get: { wireFormatOverride ?? kind.wireFormat },
                                set: { next in
                                    wireFormatOverride = (next == kind.wireFormat) ? nil : next
                                }
                            )
                        ) {
                            Text(AIWireFormat.openAIChatCompletions.localizedPickerTitle)
                                .tag(AIWireFormat.openAIChatCompletions)
                            Text(AIWireFormat.openAIResponses.localizedPickerTitle)
                                .tag(AIWireFormat.openAIResponses)
                        }
                    }

                    HStack(spacing: 8) {
                        let keyLabel = kind.requiresAPIKey
                            ? String(localized: "API Key", bundle: .module)
                            : String(localized: "API Key (optional)", bundle: .module)
                        if showAPIKey {
                            TextField(keyLabel, text: $apiKey)
                                .font(.body.monospaced())
                        } else {
                            SecureField(keyLabel, text: $apiKey)
                                .font(.body.monospaced())
                        }

                        Button {
                            showAPIKey.toggle()
                        } label: {
                            Image(systemName: showAPIKey ? "eye.slash" : "eye")
                                .font(.system(size: 12.5))
                                .foregroundStyle(.secondary)
                                .frame(width: 24, height: 22)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(showAPIKey
                            ? String(localized: "Hide API Key", bundle: .module)
                            : String(localized: "Show API Key", bundle: .module))
                    }

                    // Inline connection verification & model fetch status
                    HStack(spacing: 10) {
                        Button {
                            runConnectionTest()
                        } label: {
                            if isTesting {
                                HStack(spacing: 6) {
                                    ProgressView().controlSize(.small)
                                    Text(String(localized: "Testing connection…", bundle: .module))
                                }
                            } else {
                                Label(
                                    String(localized: "Test Connection & Fetch Models", bundle: .module),
                                    systemImage: "bolt.horizontal"
                                )
                            }
                        }
                        .buttonStyle(.bordered)
                        .disabled(isTesting || baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                        Spacer()

                        if let result = testResult {
                            HStack(spacing: 5) {
                                Image(systemName: result.succeeded ? "checkmark.circle.fill" : "xmark.circle.fill")
                                    .foregroundStyle(result.succeeded ? AssistantTheme.successColor : AssistantTheme.dangerColor)
                                Text(result.succeeded ? "\(result.message) (\(result.latencyMs) ms)" : result.message)
                                    .font(.caption)
                                    .foregroundStyle(result.succeeded ? AssistantTheme.successColor : AssistantTheme.dangerColor)
                                    .lineLimit(2)
                            }
                        } else if let fetchError {
                            HStack(spacing: 5) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundStyle(AssistantTheme.dangerColor)
                                Text(fetchError)
                                    .font(.caption)
                                    .foregroundStyle(AssistantTheme.dangerColor)
                                    .lineLimit(2)
                            }
                        } else if let fetchMessage {
                            Text(fetchMessage)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                } header: {
                    Text(String(localized: "Endpoint & Credentials", bundle: .module))
                }

                // Embedded Native Models Section
                embeddedModelsSection(existing: existing)

                // Collapsed Advanced Section
                Section {
                    DisclosureGroup(String(localized: "Advanced", bundle: .module), isExpanded: $advancedExpanded) {
                        TextField(
                            String(localized: "Custom User-Agent (optional)", bundle: .module),
                            text: $customUserAgent
                        )

                        TextField(
                            String(localized: "Temperature (0.0 – 2.0, optional)", bundle: .module),
                            text: $temperatureText
                        )
                        .font(.body.monospacedDigit())

                        TextField(
                            String(localized: "Max Output Tokens (optional)", bundle: .module),
                            text: $maxOutputTokensText
                        )
                        .font(.body.monospacedDigit())

                        AIProviderCapabilitiesOverrideEditor(
                            override: $preservedCapabilitiesOverride,
                            inferred: AssistantModelCapabilities.inferred(modelID: model, providerKind: kind)
                        )

                        AIProviderCustomHeadersEditor(rows: $headerRows)

                        AIProviderAdditionalBodyEditor(jsonText: $additionalBodyJSON)

                        if existing != nil {
                            Toggle(String(localized: "Enabled", bundle: .module), isOn: $isEnabled)
                        }
                    }
                }
            }
            .formStyle(.grouped)
        }

        @ViewBuilder
        private func embeddedModelsSection(existing: AIProviderConfig?) -> some View {
            let baseModels = baseModelIDs
            let allModels = AIModelCatalog.deduplicated([model] + pinnedModels + baseModels)
            let currentVendorGroups = AIModelCatalog.vendorGroups(for: allModels)
            let currentShowsBrandIcons = currentVendorGroups.filter { $0.brandKind != nil }.count >= 2
            let partitioned = AIModelCatalog.partitioned(
                models: [model] + baseModels,
                pinnedModels: pinnedModels,
                recommendedModels: kind.recommendedModels,
                providerKind: kind,
                vendorKey: selectedVendorKey,
                filter: modelFilter,
                query: modelSearch
            )
            let trimmedQuery = modelSearch.trimmingCharacters(in: .whitespacesAndNewlines)
            let exactMatch = !trimmedQuery.isEmpty && allModels.contains { $0.caseInsensitiveCompare(trimmedQuery) == .orderedSame }

            Section {
                // Default Model input (full width for long provider-prefixed IDs)
                TextField(String(localized: "Model ID", bundle: .module), text: $model)
                    .font(.body.monospaced())

                // Clean left-aligned inline search + neutral filter menu
                if allModels.count > 4 {
                    HStack(spacing: 8) {
                        HStack(spacing: 6) {
                            Image(systemName: "magnifyingglass")
                                .foregroundStyle(.secondary)
                                .font(.system(size: 11.5))
                            TextField(
                                "",
                                text: $modelSearch,
                                prompt: Text(String(localized: "Filter or enter custom model ID…", bundle: .module))
                            )
                            .labelsHidden()
                            .multilineTextAlignment(.leading)
                            .textFieldStyle(.plain)
                            .font(.system(size: 12))
                            if !modelSearch.isEmpty {
                                Button {
                                    modelSearch = ""
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .foregroundStyle(.secondary)
                                        .font(.system(size: 11))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 7, style: .continuous))

                        Menu {
                            Section(String(localized: "Filter", bundle: .module)) {
                                ForEach(AIModelFilter.allCases) { filter in
                                    Button {
                                        modelFilter = filter
                                    } label: {
                                        Label(
                                            filter.localizedTitle,
                                            systemImage: modelFilter == filter ? "checkmark" : filter.systemImage
                                        )
                                    }
                                }
                            }
                            if currentShowsBrandIcons {
                                Section(String(localized: "All Vendors", bundle: .module)) {
                                    Button {
                                        selectedVendorKey = nil
                                    } label: {
                                        if selectedVendorKey == nil {
                                            Label(String(localized: "All Vendors", bundle: .module), systemImage: "checkmark")
                                        } else {
                                            Text(String(localized: "All Vendors", bundle: .module))
                                        }
                                    }
                                    ForEach(currentVendorGroups) { vendor in
                                        Button {
                                            selectedVendorKey = vendor.key
                                        } label: {
                                            if selectedVendorKey == vendor.key {
                                                Label(vendor.displayName, systemImage: "checkmark")
                                            } else {
                                                Text(vendor.displayName)
                                            }
                                        }
                                    }
                                }
                            }
                            if hasActiveModelFilter {
                                Divider()
                                Button(String(localized: "Reset Filters", bundle: .module)) {
                                    resetModelFilters()
                                }
                            }
                        } label: {
                            Image(systemName: hasActiveModelFilter
                                ? "line.3.horizontal.decrease.circle.fill"
                                : "line.3.horizontal.decrease.circle")
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(hasActiveModelFilter ? theme.accentColor : Color.secondary)
                                .frame(width: 24, height: 24)
                        }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .tint(hasActiveModelFilter ? theme.accentColor : .secondary)
                        .fixedSize()
                        .help(String(localized: "Filter", bundle: .module))
                    }
                }

                if !trimmedQuery.isEmpty, !exactMatch {
                    Button {
                        addAndSelectCustomModel(trimmedQuery, existing: existing)
                    } label: {
                        Label(
                            String(localized: "Use custom model \"\(trimmedQuery)\"", bundle: .module),
                            systemImage: "plus.circle"
                        )
                        .font(.system(size: 12))
                        .foregroundStyle(theme.accentColor)
                    }
                    .buttonStyle(.plain)
                }

                // Embedded model list (renders inline when <= 6 items to avoid clipping; scrolls when long)
                if partitioned.isEmpty {
                    VStack(spacing: 6) {
                        Text(String(localized: "No matching models", bundle: .module))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        if hasActiveModelFilter || !modelSearch.isEmpty {
                            Button(String(localized: "Reset Filters", bundle: .module)) {
                                resetModelFilters()
                            }
                            .buttonStyle(.link)
                            .font(.caption)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                } else {
                    let totalVisible = partitioned.pinned.count + partitioned.others.count
                    let rows = LazyVStack(alignment: .leading, spacing: 1) {
                        if !partitioned.pinned.isEmpty {
                            modelSubheader(String(localized: "Pinned", bundle: .module))
                            ForEach(partitioned.pinned) { info in
                                MacEmbeddedModelRow(
                                    info: info,
                                    showsVendorAvatar: currentShowsBrandIcons,
                                    isSelected: model.caseInsensitiveCompare(info.id) == .orderedSame,
                                    onSelect: { model = info.id },
                                    onTogglePin: { toggleDraftPin(info.id, existing: existing) }
                                )
                            }
                        }

                        if !partitioned.others.isEmpty {
                            if !partitioned.pinned.isEmpty {
                                modelSubheader(String(localized: "All Models", bundle: .module))
                                    .padding(.top, 6)
                            }
                            ForEach(partitioned.others) { info in
                                MacEmbeddedModelRow(
                                    info: info,
                                    showsVendorAvatar: currentShowsBrandIcons,
                                    isSelected: model.caseInsensitiveCompare(info.id) == .orderedSame,
                                    onSelect: { model = info.id },
                                    onTogglePin: { toggleDraftPin(info.id, existing: existing) }
                                )
                            }
                        }
                    }
                    .padding(.vertical, 2)

                    if totalVisible > 6 {
                        ScrollView {
                            rows
                        }
                        .frame(height: 224)
                    } else {
                        rows
                    }
                }
            } header: {
                HStack(spacing: 8) {
                    Text(String(localized: "Models", bundle: .module))
                    Text("(\(allModels.count))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Spacer()
                    if !pinnedModels.isEmpty {
                        Label("\(pinnedModels.count)", systemImage: "star.fill")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.orange)
                    }
                    Button {
                        fetchModels()
                    } label: {
                        if isFetchingModels {
                            ProgressView().controlSize(.mini)
                        } else {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(.secondary)
                                .frame(width: 20, height: 20)
                                .contentShape(Rectangle())
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(isFetchingModels || baseURL.allSatisfy(\.isWhitespace))
                    .help(String(localized: "Fetch Models", bundle: .module))
                }
            } footer: {
                let caps = preservedCapabilitiesOverride ?? AssistantModelCapabilities.inferred(modelID: model, providerKind: kind)
                let summary = AIModelCapabilityGlyphs.summaryText(for: caps)
                if !summary.isEmpty {
                    Text(String(localized: "Selected model capabilities: \(summary)", bundle: .module))
                }
            }
        }

        private func modelSubheader(_ title: String) -> some View {
            Text(title)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.tertiary)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
        }

        // MARK: - Actions

        func selectInitialItem() {
            switch store.activeSelection {
            case let .custom(id):
                if let provider = store.provider(id: id) {
                    selection = .provider(provider.id)
                    loadForEditing(provider)
                    return
                }
            case .appleIntelligence, .applePrivateCloudCompute:
                if store.isAppleIntelligenceReady || store.isPrivateCloudComputeReady {
                    selection = .appleIntelligence
                    return
                }
            }
            if let first = store.providers.first {
                selection = .provider(first.id)
                loadForEditing(first)
            } else {
                selection = .addNew
                addStep = .choosePreset
            }
        }

        func cancelEditorTasks() {
            apiKeyTask?.cancel()
            apiKeyTask = nil
            connectionTestTask?.cancel()
            connectionTestTask = nil
            fetchModelsTask?.cancel()
            fetchModelsTask = nil
            isTesting = false
            isFetchingModels = false
        }

        func beginConfiguringNew(_ next: AIProviderKind) {
            cancelEditorTasks()
            loadedProviderID = nil
            let oldKind = kind
            kind = next
            if name.isEmpty || name == oldKind.displayName {
                name = next.displayName
            }
            baseURL = next.defaultBaseURL
            appendV1Suffix = next.defaultAppendV1Suffix
            wireFormatOverride = nil
            model = next.defaultModel
            apiKey = ""
            showAPIKey = false
            customUserAgent = ""
            customIcon = nil
            headerRows = []
            additionalBodyJSON = ""
            temperatureText = ""
            maxOutputTokensText = ""
            preservedCapabilitiesOverride = nil
            preservedCustomBackendID = nil
            isEnabled = true
            discoveredModels = next.recommendedModels
            pinnedModels = []
            testResult = nil
            fetchMessage = nil
            fetchError = nil
            advancedExpanded = false
            resetModelFilters()
            withAnimation(.snappy(duration: 0.2)) {
                addStep = .configure
            }
        }

        func resetModelFilters() {
            modelSearch = ""
            modelFilter = .all
            selectedVendorKey = nil
        }

        func loadForEditing(_ provider: AIProviderConfig) {
            cancelEditorTasks()
            loadedProviderID = provider.id
            kind = provider.kind
            name = provider.name
            baseURL = provider.baseURL
            appendV1Suffix = provider.appendV1Suffix
            wireFormatOverride = provider.wireFormatOverride
            model = provider.model
            customUserAgent = provider.customUserAgent ?? ""
            customIcon = provider.customIcon
            headerRows = AIProviderHeaderRow.from(provider.customHeaders)
            additionalBodyJSON = AIProviderBodyFieldsJSONCodec.encode(provider.additionalBodyFields)
            temperatureText = AIProviderBodyFieldsJSONCodec.formatOptionalDouble(provider.temperature)
            maxOutputTokensText = AIProviderBodyFieldsJSONCodec.formatOptionalInt(provider.maxOutputTokens)
            preservedCapabilitiesOverride = provider.capabilitiesOverride
            preservedCustomBackendID = provider.customBackendID
            isEnabled = provider.isEnabled
            discoveredModels = provider.availableModels
            pinnedModels = provider.pinnedModels
            apiKey = ""
            showAPIKey = false
            testResult = nil
            fetchMessage = nil
            fetchError = nil
            advancedExpanded = !(provider.customUserAgent ?? "").isEmpty
                || !provider.customHeaders.isEmpty
                || !provider.additionalBodyFields.isEmpty
                || provider.capabilitiesOverride != nil
                || provider.temperature != nil
                || provider.maxOutputTokens != nil
                || !provider.isEnabled
            resetModelFilters()

            let targetID = provider.id
            apiKeyTask = Task { @MainActor in
                let fetched = await store.apiKeyAsync(for: targetID)
                guard !Task.isCancelled, editingProviderID == targetID, apiKey.isEmpty else { return }
                apiKey = fetched ?? ""
            }
        }

        private func toggleDraftPin(_ modelID: String, existing: AIProviderConfig?) {
            AssistantHaptics.play(.lightTap, strength: assistant.hapticStrength)
            if let idx = pinnedModels.firstIndex(where: { $0.caseInsensitiveCompare(modelID) == .orderedSame }) {
                pinnedModels.remove(at: idx)
            } else {
                pinnedModels.insert(modelID, at: 0)
            }
            if let existing {
                store.togglePinnedModel(modelID, for: existing.id)
            }
        }

        private func addAndSelectCustomModel(_ modelID: String, existing: AIProviderConfig?) {
            model = modelID
            if !discoveredModels.contains(where: { $0.caseInsensitiveCompare(modelID) == .orderedSame }) {
                discoveredModels.insert(modelID, at: 0)
            }
            if let existing {
                store.addCustomModel(modelID, for: existing.id, selectAsDefault: true)
            }
            modelSearch = ""
        }

        @discardableResult
        func saveProvider(existing: AIProviderConfig?) -> Bool {
            let cfg = draftConfig
            do {
                if existing != nil {
                    try store.updateProvider(cfg, apiKey: apiKey)
                    selection = .provider(cfg.id)
                } else {
                    try store.addProvider(cfg, apiKey: apiKey, makeActive: true)
                    selection = .provider(cfg.id)
                    if let created = store.provider(id: cfg.id) {
                        loadForEditing(created)
                    }
                }
                AssistantHaptics.play(.success, strength: assistant.hapticStrength)
                return true
            } catch {
                saveError = error.localizedDescription
                AssistantHaptics.play(.error, strength: assistant.hapticStrength)
                return false
            }
        }

        func runConnectionTest() {
            connectionTestTask?.cancel()
            isTesting = true
            testResult = nil
            fetchMessage = nil
            fetchError = nil
            let cfg = draftConfig
            let targetSelection = selection
            let keyOverride = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
            connectionTestTask = Task {
                let result = await store.testConnection(for: cfg, apiKeyOverride: keyOverride)
                guard !Task.isCancelled, selection == targetSelection else { return }
                testResult = result
                AssistantHaptics.play(result.succeeded ? .success : .error, strength: assistant.hapticStrength)
                if !result.discoveredModels.isEmpty {
                    discoveredModels = result.discoveredModels
                    if model.allSatisfy(\.isWhitespace),
                       let first = result.discoveredModels.first
                    {
                        model = first
                    }
                }
                isTesting = false
            }
        }

        func fetchModels() {
            fetchModelsTask?.cancel()
            isFetchingModels = true
            fetchError = nil
            fetchMessage = nil
            let cfg = draftConfig
            let targetSelection = selection
            let keyOverride = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
            fetchModelsTask = Task {
                do {
                    let models = try await store.fetchModels(for: cfg, apiKeyOverride: keyOverride)
                    guard !Task.isCancelled, selection == targetSelection else { return }
                    if !models.isEmpty {
                        discoveredModels = models
                        fetchMessage = String(localized: "Fetched \(models.count) models", bundle: .module)
                        if model.allSatisfy(\.isWhitespace) {
                            model = models[0]
                        }
                    } else {
                        fetchMessage = String(localized: "Provider returned no models", bundle: .module)
                    }
                } catch {
                    guard !Task.isCancelled, selection == targetSelection else { return }
                    fetchError = error.localizedDescription
                }
                if selection == targetSelection {
                    isFetchingModels = false
                }
            }
        }
    }
#endif
