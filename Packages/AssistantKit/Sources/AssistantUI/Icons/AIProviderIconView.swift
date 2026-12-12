//
//  AIProviderIconView.swift
//  AssistantUI
//
//  Cross-platform provider brand icon badge, inline picker label, and
//  customizable brand-logo / SF Symbol / accent-tint picker sheet.
//

import AssistantKit
import SwiftUI

// MARK: - Icon Source Resolution

public nonisolated enum AIProviderIconSource: Equatable, Sendable {
    case appleIntelligence
    case brandAsset(String, fallbackTint: AIProviderIconTint)
    case symbol(String, tint: AIProviderIconTint)

    public static func from(provider: AIProviderConfig) -> AIProviderIconSource {
        resolve(for: provider)
    }

    public static func from(kind: AIProviderKind, customIcon: AIProviderCustomIcon? = nil) -> AIProviderIconSource {
        if let custom = customIcon {
            let tint = AIProviderIconTint(rawValue: custom.tintName) ?? .accent
            switch custom.kind {
            case .brandAsset:
                return .brandAsset(custom.value, fallbackTint: tint)
            case .symbol:
                return .symbol(custom.value, tint: tint)
            }
        }
        return resolve(for: kind)
    }

    @MainActor
    public static func from(selection: AIActiveSelection, store: AIProviderStore) -> AIProviderIconSource {
        switch selection {
        case .appleIntelligence, .applePrivateCloudCompute:
            return .appleIntelligence
        case let .custom(providerId):
            if let cfg = store.provider(id: providerId) {
                return resolve(for: cfg)
            }
            return .symbol("cpu", tint: .accent)
        }
    }

    public static func resolve(for config: AIProviderConfig) -> AIProviderIconSource {
        if let custom = config.customIcon {
            let tint = AIProviderIconTint(rawValue: custom.tintName) ?? .accent
            switch custom.kind {
            case .brandAsset:
                return .brandAsset(custom.value, fallbackTint: tint)
            case .symbol:
                return .symbol(custom.value, tint: tint)
            }
        }
        return resolve(for: config.kind)
    }

    public static func resolve(for kind: AIProviderKind) -> AIProviderIconSource {
        switch kind {
        case .openAI:
            .brandAsset("ai-provider-openai", fallbackTint: .green)
        case .anthropic:
            .brandAsset("ai-provider-claude", fallbackTint: .orange)
        case .gemini:
            .brandAsset("ai-provider-gemini", fallbackTint: .blue)
        case .deepSeek:
            .brandAsset("ai-provider-deepseek", fallbackTint: .indigo)
        case .openRouter:
            .brandAsset("ai-provider-openrouter", fallbackTint: .purple)
        case .magpie:
            .brandAsset("ai-provider-magpie", fallbackTint: .teal)
        case .xAI:
            .brandAsset("ai-provider-xai", fallbackTint: .neutral)
        case .ollama:
            .brandAsset("ai-provider-ollama", fallbackTint: .neutral)
        case .openAICompatible:
            .symbol("server.rack", tint: .cyan)
        case .anthropicCompatible:
            .brandAsset("ai-provider-anthropic", fallbackTint: .pink)
        }
    }

    public var isMonochromeTemplate: Bool {
        guard case let .brandAsset(name, _) = self else { return true }
        switch name {
        case "ai-provider-openai",
             "ai-provider-anthropic",
             "ai-provider-openrouter",
             "ai-provider-ollama",
             "ai-provider-xai":
            return true
        default:
            return false
        }
    }
}

public nonisolated enum AIProviderIconTint: String, CaseIterable, Identifiable, Sendable {
    case accent
    case green
    case orange
    case blue
    case indigo
    case purple
    case teal
    case cyan
    case pink
    case neutral

    public var id: String { rawValue }

    public var color: Color {
        switch self {
        case .accent: .accentColor
        case .green: .green
        case .orange: .orange
        case .blue: .blue
        case .indigo: .indigo
        case .purple: .purple
        case .teal: .teal
        case .cyan: .cyan
        case .pink: .pink
        case .neutral: .primary
        }
    }

    public var localizedName: String {
        switch self {
        case .accent: String(localized: "Accent", bundle: .module)
        case .green: String(localized: "Green", bundle: .module)
        case .orange: String(localized: "Orange", bundle: .module)
        case .blue: String(localized: "Blue", bundle: .module)
        case .indigo: String(localized: "Indigo", bundle: .module)
        case .purple: String(localized: "Purple", bundle: .module)
        case .teal: String(localized: "Teal", bundle: .module)
        case .cyan: String(localized: "Cyan", bundle: .module)
        case .pink: String(localized: "Pink", bundle: .module)
        case .neutral: String(localized: "Neutral", bundle: .module)
        }
    }
}

// MARK: - Brand & Symbol Gallery Catalog

public nonisolated struct AIBrandAssetChoice: Identifiable, Hashable, Sendable {
    public let assetName: String
    public let label: String
    public let defaultTint: AIProviderIconTint

    public var id: String { assetName }

    public static let allChoices: [AIBrandAssetChoice] = [
        AIBrandAssetChoice(assetName: "ai-provider-openai", label: "OpenAI", defaultTint: .green),
        AIBrandAssetChoice(assetName: "ai-provider-claude", label: "Claude", defaultTint: .orange),
        AIBrandAssetChoice(assetName: "ai-provider-anthropic", label: "Anthropic", defaultTint: .pink),
        AIBrandAssetChoice(assetName: "ai-provider-gemini", label: "Gemini", defaultTint: .blue),
        AIBrandAssetChoice(assetName: "ai-provider-deepseek", label: "DeepSeek", defaultTint: .indigo),
        AIBrandAssetChoice(assetName: "ai-provider-openrouter", label: "OpenRouter", defaultTint: .purple),
        AIBrandAssetChoice(assetName: "ai-provider-magpie", label: "Magpie", defaultTint: .teal),
        AIBrandAssetChoice(assetName: "ai-provider-ollama", label: "Ollama", defaultTint: .neutral),
        AIBrandAssetChoice(assetName: "ai-provider-xai", label: "xAI Grok", defaultTint: .neutral),
    ]

    public static let symbolChoices: [String] = [
        "sparkles",
        "cpu",
        "brain.head.profile",
        "server.rack",
        "network",
        "bolt.circle",
        "wand.and.stars",
        "desktopcomputer",
        "terminal",
        "cloud",
        "cube.transparent",
        "slider.horizontal.3",
    ]
}

// MARK: - Cross-Platform Badge & Inline Icons

public nonisolated enum AIProviderBadgeSize: Sendable {
    case compact
    case regular
    case large

    public var points: CGFloat {
        switch self {
        case .compact: 24
        case .regular: 32
        case .large: 46
        }
    }
}

public struct AIProviderBadgeView: View, Equatable {
    let source: AIProviderIconSource
    var size: CGFloat
    var isAppleIntelligence: Bool
    var isDimmed: Bool

    public init(config: AIProviderConfig, size: CGFloat = 28, isDimmed: Bool = false) {
        source = AIProviderIconSource.resolve(for: config)
        self.size = size
        isAppleIntelligence = false
        self.isDimmed = isDimmed
    }

    public init(kind: AIProviderKind, size: CGFloat = 28, isDimmed: Bool = false) {
        source = AIProviderIconSource.resolve(for: kind)
        self.size = size
        isAppleIntelligence = false
        self.isDimmed = isDimmed
    }

    public init(selection: AIActiveSelection, providerStore: AIProviderStore, size: CGFloat = 28, isDimmed: Bool = false) {
        let resolved = AIProviderIconSource.from(selection: selection, store: providerStore)
        source = resolved
        self.size = size
        isAppleIntelligence = (resolved == .appleIntelligence)
        self.isDimmed = isDimmed
    }

    public init(source: AIProviderIconSource, size: CGFloat = 28, isAppleIntelligence: Bool = false, isDimmed: Bool = false) {
        self.source = source
        self.size = size
        self.isAppleIntelligence = isAppleIntelligence || (source == .appleIntelligence)
        self.isDimmed = isDimmed
    }

    public init(config: AIProviderConfig, badgeSize: AIProviderBadgeSize, isDimmed: Bool = false) {
        self.init(config: config, size: badgeSize.points, isDimmed: isDimmed)
    }

    public init(kind: AIProviderKind, badgeSize: AIProviderBadgeSize, isDimmed: Bool = false) {
        self.init(kind: kind, size: badgeSize.points, isDimmed: isDimmed)
    }

    public init(source: AIProviderIconSource, badgeSize: AIProviderBadgeSize, isDimmed: Bool = false) {
        self.init(source: source, size: badgeSize.points, isDimmed: isDimmed)
    }

    private var glyphSize: CGFloat {
        max(12, round(size * 0.54))
    }

    private var cornerRadius: CGFloat {
        round(size * 0.28)
    }

    public var body: some View {
        Group {
            if isAppleIntelligence || source == .appleIntelligence {
                Image(systemName: AssistantSystemSymbols.appleIntelligence)
                    .font(.system(size: glyphSize, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: size, height: size)
                    .background(
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .fill(
                                LinearGradient(
                                    colors: [.pink, .purple, .blue],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                    )
            } else {
                switch source {
                case .appleIntelligence:
                    EmptyView()
                case let .brandAsset(name, tint):
                    ZStack {
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .fill(tint.color.opacity(0.14))
                        if source.isMonochromeTemplate {
                            Image(name, bundle: .module)
                                .renderingMode(.template)
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                                .foregroundStyle(tint.color)
                                .frame(width: glyphSize, height: glyphSize)
                        } else {
                            Image(name, bundle: .module)
                                .renderingMode(.original)
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                                .frame(width: glyphSize, height: glyphSize)
                        }
                    }
                    .frame(width: size, height: size)
                case let .symbol(symbolName, tint):
                    ZStack {
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .fill(tint.color.opacity(0.14))
                        Image(systemName: symbolName)
                            .font(.system(size: glyphSize * 0.88, weight: .semibold))
                            .foregroundStyle(tint.color)
                    }
                    .frame(width: size, height: size)
                }
            }
        }
        .opacity(isDimmed ? 0.45 : 1)
    }
}

public struct AIProviderInlineIcon: View, Equatable {
    let source: AIProviderIconSource
    var size: CGFloat
    var isAppleIntelligence: Bool

    public init(config: AIProviderConfig, size: CGFloat = 14) {
        source = AIProviderIconSource.resolve(for: config)
        self.size = size
        isAppleIntelligence = false
    }

    public init(kind: AIProviderKind, size: CGFloat = 14) {
        source = AIProviderIconSource.resolve(for: kind)
        self.size = size
        isAppleIntelligence = false
    }

    public init(selection: AIActiveSelection, providerStore: AIProviderStore, size: CGFloat = 14) {
        let resolved = AIProviderIconSource.from(selection: selection, store: providerStore)
        source = resolved
        self.size = size
        isAppleIntelligence = (resolved == .appleIntelligence)
    }

    public init(source: AIProviderIconSource, size: CGFloat = 14) {
        self.source = source
        self.size = size
        isAppleIntelligence = (source == .appleIntelligence)
    }

    public var body: some View {
        if isAppleIntelligence || source == .appleIntelligence {
            Image(systemName: AssistantSystemSymbols.appleIntelligence)
                .font(.system(size: size, weight: .medium))
                .foregroundStyle(.purple)
        } else {
            switch source {
            case .appleIntelligence:
                Image(systemName: AssistantSystemSymbols.appleIntelligence)
                    .font(.system(size: size, weight: .medium))
                    .foregroundStyle(.purple)
            case let .brandAsset(name, tint):
                if source.isMonochromeTemplate {
                    Image(name, bundle: .module)
                        .renderingMode(.template)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .foregroundStyle(tint.color)
                        .frame(width: size, height: size)
                } else {
                    Image(name, bundle: .module)
                        .renderingMode(.original)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: size, height: size)
                }
            case let .symbol(symbolName, tint):
                Image(systemName: symbolName)
                    .font(.system(size: size, weight: .medium))
                    .foregroundStyle(tint.color)
            }
        }
    }
}

public struct AIProviderMenuLabel: View {
    let title: String
    let selection: AIActiveSelection
    let providerStore: AIProviderStore

    public init(title: String, selection: AIActiveSelection, providerStore: AIProviderStore) {
        self.title = title
        self.selection = selection
        self.providerStore = providerStore
    }

    public var body: some View {
        HStack(spacing: 6) {
            AIProviderInlineIcon(selection: selection, providerStore: providerStore, size: 13)
            Text(title)
        }
    }
}

// MARK: - Icon Picker Sheet

public struct AIProviderIconPickerSheet: View {
    @Environment(\.dismiss) private var dismiss

    let kind: AIProviderKind
    @Binding var customIcon: AIProviderCustomIcon?

    @State private var selectedMode: AIProviderCustomIcon.Kind
    @State private var selectedValue: String
    @State private var selectedTint: AIProviderIconTint

    public init(kind: AIProviderKind, customIcon: Binding<AIProviderCustomIcon?>) {
        self.kind = kind
        _customIcon = customIcon
        let initial = customIcon.wrappedValue
        switch initial?.kind {
        case .brandAsset:
            _selectedMode = State(initialValue: .brandAsset)
            _selectedValue = State(initialValue: initial?.value ?? "ai-provider-openai")
            _selectedTint = State(initialValue: AIProviderIconTint(rawValue: initial?.tintName ?? "") ?? .accent)
        case .symbol:
            _selectedMode = State(initialValue: .symbol)
            _selectedValue = State(initialValue: initial?.value ?? kind.systemImage)
            _selectedTint = State(initialValue: AIProviderIconTint(rawValue: initial?.tintName ?? "") ?? .accent)
        case nil:
            switch AIProviderIconSource.resolve(for: kind) {
            case .appleIntelligence:
                _selectedMode = State(initialValue: .symbol)
                _selectedValue = State(initialValue: AssistantSystemSymbols.appleIntelligence)
                _selectedTint = State(initialValue: .purple)
            case let .brandAsset(name, tint):
                _selectedMode = State(initialValue: .brandAsset)
                _selectedValue = State(initialValue: name)
                _selectedTint = State(initialValue: tint)
            case let .symbol(sym, tint):
                _selectedMode = State(initialValue: .symbol)
                _selectedValue = State(initialValue: sym)
                _selectedTint = State(initialValue: tint)
            }
        }
    }

    private var previewSource: AIProviderIconSource {
        switch selectedMode {
        case .brandAsset: .brandAsset(selectedValue, fallbackTint: selectedTint)
        case .symbol: .symbol(selectedValue, tint: selectedTint)
        }
    }

    public var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    previewHeader
                    brandSection
                    symbolSection
                    tintSection
                }
                .padding(18)
            }
            .navigationTitle(String(localized: "Provider Icon", bundle: .module))
            #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
            #endif
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(String(localized: "Reset", bundle: .module)) {
                            customIcon = nil
                            dismiss()
                        }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(String(localized: "Done", bundle: .module)) {
                            customIcon = AIProviderCustomIcon(
                                kind: selectedMode,
                                value: selectedValue,
                                tintName: selectedTint.rawValue
                            )
                            dismiss()
                        }
                    }
                }
        }
        #if os(macOS)
        .frame(minWidth: 420, idealWidth: 460, minHeight: 480)
        #endif
    }

    private var previewHeader: some View {
        HStack(spacing: 14) {
            AIProviderBadgeView(source: previewSource, size: 48)
            VStack(alignment: .leading, spacing: 2) {
                Text(kind.displayName)
                    .font(.headline)
                Text(selectedMode == .brandAsset
                    ? String(localized: "Brand Logo", bundle: .module)
                    : String(localized: "SF Symbol", bundle: .module))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.primary.opacity(0.05))
        )
    }

    private var brandSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(String(localized: "Brand Logos", bundle: .module))
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 74), spacing: 10)], spacing: 10) {
                ForEach(AIBrandAssetChoice.allChoices) { choice in
                    let isSelected = selectedMode == .brandAsset && selectedValue == choice.assetName
                    Button {
                        selectedMode = .brandAsset
                        selectedValue = choice.assetName
                        selectedTint = choice.defaultTint
                    } label: {
                        VStack(spacing: 6) {
                            AIProviderBadgeView(
                                source: .brandAsset(choice.assetName, fallbackTint: choice.defaultTint),
                                size: 36
                            )
                            Text(choice.label)
                                .font(.caption2)
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(isSelected ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.04))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .strokeBorder(isSelected ? Color.accentColor : Color.clear, lineWidth: 1.5)
                                )
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var symbolSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(String(localized: "Symbols", bundle: .module))
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 48), spacing: 10)], spacing: 10) {
                ForEach(AIBrandAssetChoice.symbolChoices, id: \.self) { symbol in
                    let isSelected = selectedMode == .symbol && selectedValue == symbol
                    Button {
                        selectedMode = .symbol
                        selectedValue = symbol
                    } label: {
                        AIProviderBadgeView(
                            source: .symbol(symbol, tint: selectedTint),
                            size: 38
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(isSelected ? Color.accentColor : Color.clear, lineWidth: 2)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var tintSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(String(localized: "Tint Color", bundle: .module))
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 34), spacing: 10)], spacing: 10) {
                ForEach(AIProviderIconTint.allCases) { tint in
                    let isSelected = selectedTint == tint
                    Button {
                        selectedTint = tint
                    } label: {
                        Circle()
                            .fill(tint.color)
                            .frame(width: 28, height: 28)
                            .overlay(
                                Circle()
                                    .strokeBorder(.white, lineWidth: isSelected ? 2 : 0)
                                    .padding(2)
                            )
                            .overlay(
                                Circle()
                                    .strokeBorder(isSelected ? Color.primary : Color.clear, lineWidth: 1.5)
                            )
                    }
                    .buttonStyle(.plain)
                    .help(tint.localizedName)
                }
            }
        }
    }
}
