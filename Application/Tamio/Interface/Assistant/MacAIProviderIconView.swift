//
//  MacAIProviderIconView.swift
//  Tamio
//
//  Thin Tamio adapter forwarding provider icon badges and inline labels to
//  `AssistantUI`'s bundled brand assets.
//

import SwiftUI
import TamioAssistant
import TamioAssistantUI

typealias MacAIProviderIconSource = AIProviderIconSource

struct MacAIProviderBadgeView: View {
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

    let source: AIProviderIconSource
    var size: Size = .regular
    var isDimmed: Bool = false

    init(kind: AIProviderKind, size: Size = .regular, isDimmed: Bool = false) {
        source = AIProviderIconSource.resolve(for: kind)
        self.size = size
        self.isDimmed = isDimmed
    }

    init(provider: AIProviderConfig, size: Size = .regular, isDimmed: Bool = false) {
        source = AIProviderIconSource.resolve(for: provider)
        self.size = size
        self.isDimmed = isDimmed
    }

    init(source: AIProviderIconSource, size: Size = .regular, isDimmed: Bool = false) {
        self.source = source
        self.size = size
        self.isDimmed = isDimmed
    }

    var body: some View {
        AIProviderBadgeView(source: source, size: size.points)
            .opacity(isDimmed ? 0.45 : 1)
    }
}

struct MacAIProviderInlineIcon: View {
    let source: AIProviderIconSource
    var length: CGFloat = 14

    var body: some View {
        AIProviderInlineIcon(source: source, size: length)
    }
}
