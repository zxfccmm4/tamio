//
//  AIProviderIconView.swift
//  TamioMobile
//
//  Thin iOS adapter adding `.compact/.regular/.large` badge sizes and `length:`
//  inline icon convenience over `AssistantUI`'s bundled brand assets.
//

import SwiftUI
import TamioAssistant
import TamioAssistantUI

extension AIProviderBadgeView {
    enum Size {
        case compact
        case regular
        case large

        var points: CGFloat {
            switch self {
            case .compact: 24
            case .regular: 30
            case .large: 40
            }
        }
    }

    init(kind: AIProviderKind, size: Size = .regular, isDimmed: Bool = false) {
        self.init(source: AIProviderIconSource.resolve(for: kind), size: size, isDimmed: isDimmed)
    }

    init(provider: AIProviderConfig, size: Size = .regular, isDimmed: Bool = false) {
        self.init(source: AIProviderIconSource.resolve(for: provider), size: size, isDimmed: isDimmed)
    }

    init(source: AIProviderIconSource, size: Size = .regular, isDimmed: Bool = false) {
        _ = isDimmed
        self.init(source: source, size: size.points)
    }
}

extension AIProviderInlineIcon {
    init(kind: AIProviderKind, length: CGFloat = 15) {
        self.init(source: AIProviderIconSource.resolve(for: kind), size: length)
    }

    init(provider: AIProviderConfig, length: CGFloat = 15) {
        self.init(source: AIProviderIconSource.resolve(for: provider), size: length)
    }

    init(source: AIProviderIconSource, length: CGFloat = 15) {
        self.init(source: source, size: length)
    }
}

@MainActor
extension AIProviderMenuLabel {
    init(title: String, provider: AIProviderConfig, isSelected: Bool) {
        self.init(
            title: isSelected ? "✓ \(title)" : title,
            selection: .custom(providerId: provider.id),
            providerStore: AIProviderStore.shared
        )
    }
}
