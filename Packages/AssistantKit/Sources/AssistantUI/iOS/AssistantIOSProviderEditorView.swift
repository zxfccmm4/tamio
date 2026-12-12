//
//  AssistantIOSProviderEditorView.swift
//  AssistantUI
//
//  iOS/iPadOS two-step remote provider preset gallery and provider editor sheet.
//

import AssistantKit
import SwiftUI
import UniformTypeIdentifiers

#if os(iOS)
    import UIKit

    // MARK: - Two-Step Provider Preset Picker Sheet (iOS Native)

    public struct AssistantIOSProviderPresetPickerSheet: View {
        @Environment(\.dismiss) private var dismiss
        @Environment(\.assistantTheme) private var theme
        let store: AIProviderStore

        @State private var searchText = ""

        public init(store: AIProviderStore) {
            self.store = store
        }

        private func filteredKinds(in category: AIProviderKind.Category) -> [AIProviderKind] {
            let base = AIProviderKind.kinds(in: category)
            let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !q.isEmpty else { return base }
            return base.filter { item in
                let keyHint = item.requiresAPIKey ? "" : "no key local free"
                let haystack = "\(item.displayName) \(item.shortDescription) \(item.protocolBadgeText) \(keyHint)".lowercased()
                return haystack.contains(q)
            }
        }

        public var body: some View {
            let categorized: [(category: AIProviderKind.Category, kinds: [AIProviderKind])] = AIProviderKind.Category.allCases.compactMap { category in
                let items = filteredKinds(in: category)
                return items.isEmpty ? nil : (category, items)
            }

            NavigationStack {
                List {
                    if categorized.isEmpty {
                        ContentUnavailableView.search(text: searchText)
                            .listRowBackground(Color.clear)
                    } else {
                        ForEach(categorized, id: \.category.id) { group in
                            Section(group.category.localizedTitle) {
                                ForEach(group.kinds) { kind in
                                    NavigationLink {
                                        AssistantIOSProviderEditorView(
                                            store: store,
                                            existing: nil,
                                            initialKind: kind,
                                            embedsNavigationStack: false,
                                            onFinished: { dismiss() }
                                        )
                                    } label: {
                                        HStack(spacing: 12) {
                                            AIProviderBadgeView(kind: kind, badgeSize: .regular)
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(kind.displayName)
                                                    .font(.body.weight(.medium))
                                                    .foregroundStyle(.primary)
                                                Text(kind.shortDescription)
                                                    .font(.caption)
                                                    .foregroundStyle(.secondary)
                                            }
                                            Spacer(minLength: 6)
                                            if !kind.requiresAPIKey {
                                                Text(String(localized: "No API Key", bundle: .module))
                                                    .font(.caption2.weight(.medium))
                                                    .foregroundStyle(.secondary)
                                            }
                                        }
                                        .padding(.vertical, 2)
                                    }
                                }
                            }
                        }
                    }
                }
                .listStyle(.insetGrouped)
                .searchable(
                    text: $searchText,
                    placement: .navigationBarDrawer(displayMode: .always),
                    prompt: Text(String(localized: "Search providers or protocols…", bundle: .module))
                )
                .navigationTitle(String(localized: "Add AI Provider", bundle: .module))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(String(localized: "Cancel", bundle: .module)) { dismiss() }
                    }
                }
            }
            .tint(theme.accentColor)
        }
    }

    // MARK: - Provider Editor Sheet

    public struct AssistantIOSProviderEditorView: View {
        @Environment(\.dismiss) private var dismiss
        @Environment(\.assistantTheme) private var theme
        @Environment(\.assistantHapticStrength) private var hapticStrength

        let store: AIProviderStore
        let existing: AIProviderConfig?
        let embedsNavigationStack: Bool
        let onFinished: (() -> Void)?

        @State private var name: String
        @State private var kind: AIProviderKind
        @State private var baseURL: String
        @State private var appendV1Suffix: Bool
        @State private var wireFormatOverride: AIWireFormat?
        @State private var apiKey: String
        @State private var showKey = false
        @State private var model: String
        @State private var availableModels: [String]
        @State private var pinnedModels: [String]
        @State private var customUserAgent: String
        @State private var customIcon: AIProviderCustomIcon?
        @State private var headerRows: [AIProviderHeaderRow]
        @State private var additionalBodyJSON: String
        @State private var temperatureText: String
        @State private var maxOutputTokensText: String
        @State private var preservedCapabilitiesOverride: AssistantModelCapabilities?
        @State private var preservedCustomBackendID: String?
        @State private var isEnabled: Bool
        @State private var makeActive = true
        @State private var advancedExpanded = false

        @State private var isTesting = false
        @State private var testResult: AIProviderTestResult?
        @State private var showIconPicker = false
        @State private var showModelPicker = false
        @State private var saveError: String?
        @State private var iconZoomSourceID: String
        @Namespace private var zoomNamespace

        public init(
            store: AIProviderStore,
            existing: AIProviderConfig?,
            initialKind: AIProviderKind = .openAI,
            embedsNavigationStack: Bool = true,
            onFinished: (() -> Void)? = nil
        ) {
            self.store = store
            self.existing = existing
            self.embedsNavigationStack = embedsNavigationStack
            self.onFinished = onFinished
            let resolved = existing?.kind ?? initialKind
            _name = State(initialValue: existing?.name ?? resolved.displayName)
            _kind = State(initialValue: resolved)
            _baseURL = State(initialValue: existing?.baseURL ?? resolved.defaultBaseURL)
            _appendV1Suffix = State(initialValue: existing?.appendV1Suffix ?? resolved.defaultAppendV1Suffix)
            _wireFormatOverride = State(initialValue: existing?.wireFormatOverride)
            _apiKey = State(initialValue: "")
            _model = State(initialValue: existing?.model ?? resolved.defaultModel)
            _availableModels = State(initialValue: existing?.mergedModels ?? resolved.recommendedModels)
            _pinnedModels = State(initialValue: existing?.pinnedModels ?? [])
            _customUserAgent = State(initialValue: existing?.customUserAgent ?? "")
            _customIcon = State(initialValue: existing?.customIcon)
            _headerRows = State(initialValue: AIProviderHeaderRow.from(existing?.customHeaders ?? [:]))
            _additionalBodyJSON = State(initialValue: AIProviderBodyFieldsJSONCodec.encode(existing?.additionalBodyFields ?? [:]))
            _temperatureText = State(initialValue: AIProviderBodyFieldsJSONCodec.formatOptionalDouble(existing?.temperature))
            _maxOutputTokensText = State(initialValue: AIProviderBodyFieldsJSONCodec.formatOptionalInt(existing?.maxOutputTokens))
            _preservedCapabilitiesOverride = State(initialValue: existing?.capabilitiesOverride)
            _preservedCustomBackendID = State(initialValue: existing?.customBackendID)
            _isEnabled = State(initialValue: existing?.isEnabled ?? true)
            _advancedExpanded = State(
                initialValue: !(existing?.customUserAgent ?? "").isEmpty
                    || !(existing?.customHeaders ?? [:]).isEmpty
                    || !(existing?.additionalBodyFields ?? [:]).isEmpty
                    || existing?.capabilitiesOverride != nil
                    || existing?.temperature != nil
                    || existing?.maxOutputTokens != nil
                    || existing?.isEnabled == false
            )
            _iconZoomSourceID = State(initialValue: "provider-icon-\(existing?.id ?? UUID().uuidString)")
        }

        private var currentIconSource: AIProviderIconSource {
            AIProviderIconSource.from(kind: kind, customIcon: customIcon)
        }

        private var resolvedWireFormat: AIWireFormat {
            wireFormatOverride ?? kind.wireFormat
        }

        private var resolvedEndpointPreview: String {
            let trimmedBase = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            let candidate = trimmedBase.isEmpty ? kind.defaultBaseURL : trimmedBase
            return AIURLBuilder.endpointURL(
                baseURL: candidate,
                appendV1: appendV1Suffix,
                path: resolvedWireFormat.chatEndpointPath
            )?.absoluteString ?? AIURLBuilder.normalizedBaseURL(candidate, appendV1: appendV1Suffix)
        }

        private var mergedDraftModels: [String] {
            let base = availableModels.isEmpty ? kind.recommendedModels : availableModels
            return AIModelCatalog.deduplicated([model] + pinnedModels + base)
        }

        private var additionalBodyParseResult: Result<[String: AssistantJSONValue], AIProviderBodyFieldsJSONCodec.ParseError> {
            AIProviderBodyFieldsJSONCodec.parse(additionalBodyJSON)
        }

        private var canSave: Bool {
            let bodyValid = if case .success = additionalBodyParseResult { true } else { false }
            return !name.allSatisfy(\.isWhitespace)
                && !baseURL.allSatisfy(\.isWhitespace)
                && !model.allSatisfy(\.isWhitespace)
                && bodyValid
        }

        private var draftConfig: AIProviderConfig {
            let ua = customUserAgent.trimmingCharacters(in: .whitespacesAndNewlines)
            let parsedBodyFields: [String: AssistantJSONValue] = switch additionalBodyParseResult {
            case let .success(fields): fields
            case .failure: [:]
            }
            let resolvedOverride: AIWireFormat? = (wireFormatOverride == kind.wireFormat) ? nil : wireFormatOverride
            return AIProviderConfig(
                id: existing?.id ?? UUID().uuidString,
                name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                kind: kind,
                baseURL: baseURL.trimmingCharacters(in: .whitespacesAndNewlines),
                appendV1Suffix: appendV1Suffix,
                model: model.trimmingCharacters(in: .whitespacesAndNewlines),
                availableModels: availableModels,
                pinnedModels: pinnedModels,
                customUserAgent: ua.isEmpty ? nil : ua,
                customIcon: customIcon,
                wireFormatOverride: resolvedOverride,
                customHeaders: AIProviderHeaderRow.toDictionary(headerRows),
                additionalBodyFields: parsedBodyFields,
                capabilitiesOverride: preservedCapabilitiesOverride,
                temperature: AIProviderBodyFieldsJSONCodec.parseOptionalDouble(temperatureText, clampedTo: 0.0 ... 2.0),
                maxOutputTokens: AIProviderBodyFieldsJSONCodec.parseOptionalPositiveInt(maxOutputTokensText),
                customBackendID: preservedCustomBackendID,
                isEnabled: isEnabled,
                createdAt: existing?.createdAt ?? Date()
            )
        }

        private var quickModelPreview: [AIModelDisplayInfo] {
            let partitioned = AIModelCatalog.partitioned(
                models: [model] + availableModels,
                pinnedModels: pinnedModels,
                recommendedModels: kind.recommendedModels,
                providerKind: kind
            )
            var ordered = partitioned.all
            if let activeIdx = ordered.firstIndex(where: { $0.id.caseInsensitiveCompare(model) == .orderedSame }), activeIdx > 0 {
                let activeItem = ordered.remove(at: activeIdx)
                ordered.insert(activeItem, at: 0)
            }
            return Array(ordered.prefix(4))
        }

        public var body: some View {
            if embedsNavigationStack {
                NavigationStack {
                    editorForm
                }
            } else {
                editorForm
            }
        }

        private var editorForm: some View {
            Form {
                // Compact Horizontal Identity Card
                Section {
                    HStack(spacing: 14) {
                        Button {
                            showIconPicker = true
                        } label: {
                            ZStack(alignment: .bottomTrailing) {
                                AIProviderBadgeView(source: currentIconSource, size: 46)
                                Image(systemName: "pencil.circle.fill")
                                    .font(.system(size: 16))
                                    .foregroundStyle(.white, theme.accentColor)
                                    .offset(x: 3, y: 3)
                            }
                        }
                        .buttonStyle(.plain)
                        .assistantZoomTransitionSource(id: iconZoomSourceID, in: zoomNamespace)

                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? kind.displayName : name)
                                    .font(.headline)
                                    .lineLimit(1)
                                Text(resolvedWireFormat.displayBadgeText)
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.primary.opacity(0.06), in: Capsule())
                            }
                            Text(resolvedEndpointPreview)
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }

                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, 2)
                }

                // Provider Identity, Endpoint & Verification Section
                Section {
                    Picker(String(localized: "Provider Type", bundle: .module), selection: Binding(
                        get: { kind },
                        set: { selectKind($0) }
                    )) {
                        ForEach(AIProviderKind.allCases) { item in
                            Text(item.displayName).tag(item)
                        }
                    }

                    LabeledContent(String(localized: "Display Name", bundle: .module)) {
                        TextField(kind.displayName, text: $name)
                            .multilineTextAlignment(.trailing)
                    }

                    VStack(alignment: .leading, spacing: 3) {
                        Text(String(localized: "Base URL", bundle: .module))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField(kind.defaultBaseURL, text: $baseURL)
                            .font(.callout.monospaced())
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)
                    }
                    .padding(.vertical, 1)

                    Toggle(String(localized: "Append /v1 automatically", bundle: .module), isOn: $appendV1Suffix)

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

                    VStack(alignment: .leading, spacing: 3) {
                        Text(kind.requiresAPIKey
                            ? String(localized: "API Key", bundle: .module)
                            : String(localized: "API Key (optional)", bundle: .module))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        HStack(spacing: 8) {
                            Group {
                                if showKey {
                                    TextField("sk-...", text: $apiKey)
                                } else {
                                    SecureField("sk-...", text: $apiKey)
                                }
                            }
                            .font(.callout.monospaced())
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()

                            Button {
                                showKey.toggle()
                            } label: {
                                Image(systemName: showKey ? "eye.slash" : "eye")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 1)

                    Button {
                        Task { await runConnectionTest() }
                    } label: {
                        HStack(spacing: 8) {
                            if isTesting {
                                ProgressView().controlSize(.small)
                                Text(String(localized: "Testing connection…", bundle: .module))
                            } else {
                                Label(String(localized: "Test Connection & Fetch Models", bundle: .module), systemImage: "bolt.horizontal")
                            }
                        }
                    }
                    .disabled(isTesting || baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    if let testResult {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: testResult.succeeded ? "checkmark.circle.fill" : "xmark.circle.fill")
                                .foregroundStyle(testResult.succeeded ? AssistantTheme.successColor : AssistantTheme.dangerColor)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(testResult.message)
                                    .font(.caption)
                                    .foregroundStyle(.primary)
                                    .fixedSize(horizontal: false, vertical: true)
                                if testResult.latencyMs > 0 {
                                    Text("\(testResult.latencyMs) ms")
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                } header: {
                    Text(String(localized: "Endpoint & Credentials", bundle: .module))
                }

                // Inline Model Selection + Full Model Browser
                Section {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(String(localized: "Model ID", bundle: .module))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField(kind.defaultModel, text: $model)
                            .font(.callout.monospaced())
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                    .padding(.vertical, 1)

                    let allMerged = mergedDraftModels
                    let showsBrandIcons = AIModelCatalog.vendorGroups(for: allMerged)
                        .filter { $0.brandKind != nil }.count >= 2
                    ForEach(quickModelPreview) { info in
                        let isSelected = model.caseInsensitiveCompare(info.id) == .orderedSame
                        Button {
                            AssistantHaptics.play(.selection, strength: hapticStrength)
                            model = info.id
                        } label: {
                            AIModelRowContent(
                                info: info,
                                showsVendorAvatar: showsBrandIcons,
                                isSelected: isSelected
                            ) {
                                toggleDraftPin(info.id)
                            }
                            .equatable()
                        }
                        .buttonStyle(.plain)
                        .swipeActions(edge: .leading) {
                            Button {
                                toggleDraftPin(info.id)
                            } label: {
                                Label(
                                    info.isPinned
                                        ? String(localized: "Unpin", bundle: .module)
                                        : String(localized: "Pin", bundle: .module),
                                    systemImage: info.isPinned ? "star.slash" : "star.fill"
                                )
                            }
                            .tint(.orange)
                        }
                    }

                    Button {
                        showModelPicker = true
                    } label: {
                        HStack {
                            Text(String(localized: "Browse All Models (\(allMerged.count))", bundle: .module))
                                .foregroundStyle(theme.accentColor)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                    }
                } header: {
                    Text(String(localized: "Model", bundle: .module))
                } footer: {
                    let caps = preservedCapabilitiesOverride ?? AssistantModelCapabilities.inferred(modelID: model, providerKind: kind)
                    let summary = AIModelCapabilityGlyphs.summaryText(for: caps)
                    if !summary.isEmpty {
                        Text(String(localized: "Selected model capabilities: \(summary)", bundle: .module))
                    }
                }

                // Collapsible Advanced Section
                Section {
                    DisclosureGroup(String(localized: "Advanced", bundle: .module), isExpanded: $advancedExpanded) {
                        Toggle(String(localized: "Enabled", bundle: .module), isOn: $isEnabled)
                        if existing == nil {
                            Toggle(String(localized: "Set as Active Provider", bundle: .module), isOn: $makeActive)
                        }
                        LabeledContent(String(localized: "Temperature", bundle: .module)) {
                            TextField(String(localized: "Default", bundle: .module), text: $temperatureText)
                                .multilineTextAlignment(.trailing)
                                .keyboardType(.decimalPad)
                        }
                        LabeledContent(String(localized: "Max Output Tokens", bundle: .module)) {
                            TextField(String(localized: "Default", bundle: .module), text: $maxOutputTokensText)
                                .multilineTextAlignment(.trailing)
                                .keyboardType(.numberPad)
                        }
                        TextField(String(localized: "Custom User-Agent (optional)", bundle: .module), text: $customUserAgent)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        AIProviderCapabilitiesOverrideEditor(
                            override: $preservedCapabilitiesOverride,
                            inferred: AssistantModelCapabilities.inferred(modelID: model, providerKind: kind)
                        )
                        AIProviderCustomHeadersEditor(rows: $headerRows)
                        AIProviderAdditionalBodyEditor(jsonText: $additionalBodyJSON)
                    }
                }

                if let existing {
                    Section {
                        if store.activeSelection != .custom(providerId: existing.id) {
                            Button(String(localized: "Set as Active Provider", bundle: .module)) {
                                if saveWithoutDismiss() {
                                    store.selectActive(.custom(providerId: existing.id))
                                    finish()
                                }
                            }
                        }
                        Button(String(localized: "Delete Provider", bundle: .module), role: .destructive) {
                            store.deleteProvider(id: existing.id)
                            finish()
                        }
                    }
                }
            }
            .navigationTitle(
                existing == nil
                    ? String(localized: "Add AI Provider", bundle: .module)
                    : String(localized: "Edit AI Provider", bundle: .module)
            )
            .navigationBarTitleDisplayMode(.inline)
            .tint(theme.accentColor)
            .task(id: existing?.id) {
                guard let id = existing?.id else { return }
                let fetched = await store.apiKeyAsync(for: id)
                guard !Task.isCancelled, apiKey.isEmpty else { return }
                apiKey = fetched ?? ""
            }
            .toolbar {
                if embedsNavigationStack {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(String(localized: "Cancel", bundle: .module)) { finish() }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "Save", bundle: .module)) {
                        if saveWithoutDismiss() {
                            finish()
                        }
                    }
                    .fontWeight(.semibold)
                    .disabled(!canSave)
                }
            }
            .sheet(isPresented: $showIconPicker) {
                AIProviderIconPickerSheet(kind: kind, customIcon: $customIcon)
                    .assistantZoomTransitionDestination(id: iconZoomSourceID, in: zoomNamespace)
            }
            .sheet(isPresented: $showModelPicker) {
                AssistantIOSVendorModelPickerSheet(
                    providerName: name.isEmpty ? kind.displayName : name,
                    providerKind: kind,
                    iconSource: currentIconSource,
                    selectedModel: $model,
                    availableModels: $availableModels,
                    pinnedModels: $pinnedModels,
                    recommendedModels: kind.recommendedModels,
                    onRefreshModels: {
                        let keyOverride = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
                        return try await store.fetchModels(for: draftConfig, apiKeyOverride: keyOverride)
                    }
                )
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

        private func finish() {
            if let onFinished {
                onFinished()
            } else {
                dismiss()
            }
        }

        private func selectKind(_ newKind: AIProviderKind) {
            let oldKind = kind
            kind = newKind
            if name.isEmpty || name == oldKind.displayName { name = newKind.displayName }
            if baseURL.isEmpty || baseURL == oldKind.defaultBaseURL { baseURL = newKind.defaultBaseURL }
            appendV1Suffix = newKind.defaultAppendV1Suffix
            wireFormatOverride = nil
            if model.isEmpty || oldKind.recommendedModels.contains(model) { model = newKind.defaultModel }
            availableModels = newKind.recommendedModels
            testResult = nil
        }

        private func toggleDraftPin(_ modelID: String) {
            AssistantHaptics.play(.lightTap, strength: hapticStrength)
            if let idx = pinnedModels.firstIndex(where: { $0.caseInsensitiveCompare(modelID) == .orderedSame }) {
                pinnedModels.remove(at: idx)
            } else {
                pinnedModels.insert(modelID, at: 0)
            }
        }

        private func runConnectionTest() async {
            isTesting = true
            defer { isTesting = false }
            let keyOverride = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
            let result = await store.testConnection(for: draftConfig, apiKeyOverride: keyOverride)
            testResult = result
            AssistantHaptics.play(result.succeeded ? .success : .error, strength: hapticStrength)
            if !result.discoveredModels.isEmpty {
                availableModels = result.discoveredModels
                if model.isEmpty, let first = result.discoveredModels.first {
                    model = first
                }
            }
        }

        private func saveWithoutDismiss() -> Bool {
            do {
                if existing != nil {
                    try store.updateProvider(draftConfig, apiKey: apiKey)
                } else {
                    try store.addProvider(draftConfig, apiKey: apiKey, makeActive: makeActive)
                }
                AssistantHaptics.play(.success, strength: hapticStrength)
                return true
            } catch {
                saveError = error.localizedDescription
                AssistantHaptics.play(.error, strength: hapticStrength)
                return false
            }
        }
    }

#endif
