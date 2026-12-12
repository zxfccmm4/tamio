//
//  AssistantTheme.swift
//  AssistantUI
//
//  Self-contained design tokens, frosted/solid card chrome, uppercase section
//  labels, arrival motion modifiers, and cross-platform pasteboard helpers so
//  `AssistantUI` delivers native macOS & iOS visual craft standalone or inside
//  any host app's design system.
//

import SwiftUI

#if os(macOS)
    import AppKit
#elseif canImport(UIKit)
    import UIKit
#endif

// MARK: - Appearance-Aware Color Helper

private extension Color {
    init(assistantLight light: UInt32, dark: UInt32) {
        #if os(macOS)
            let color = NSColor(name: nil) { appearance in
                let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                let v = isDark ? dark : light
                return NSColor(
                    srgbRed: CGFloat((v >> 24) & 0xFF) / 255,
                    green: CGFloat((v >> 16) & 0xFF) / 255,
                    blue: CGFloat((v >> 8) & 0xFF) / 255,
                    alpha: CGFloat(v & 0xFF) / 255
                )
            }
            self.init(nsColor: color)
        #elseif canImport(UIKit)
            let color = UIColor { traits in
                let v = traits.userInterfaceStyle == .dark ? dark : light
                return UIColor(
                    red: CGFloat((v >> 24) & 0xFF) / 255,
                    green: CGFloat((v >> 16) & 0xFF) / 255,
                    blue: CGFloat((v >> 8) & 0xFF) / 255,
                    alpha: CGFloat(v & 0xFF) / 255
                )
            }
            self.init(uiColor: color)
        #else
            self = .clear
        #endif
    }
}

// MARK: - Card Style & Theme Tokens

public nonisolated enum AssistantComposerSurfaceStyle: Equatable, Hashable, Sendable {
    /// Clean translucent/material surface suitable for standalone apps.
    case standard
    /// Frosted material surface matching native desktop floating cards.
    case frosted
}

public struct AssistantTheme: Equatable, Sendable {
    public var accentColor: Color
    public var surfaceColor: Color
    public var secondarySurfaceColor: Color
    public var borderColor: Color
    public var composerCornerRadius: CGFloat
    public var composerSurfaceStyle: AssistantComposerSurfaceStyle

    public static let defaultAccentColor = Color(assistantLight: 0x4B49_C8FF, dark: 0x8583_FFFF)
    #if os(macOS)
        private static let defaultSurfaceColor = Color(assistantLight: 0xFFFF_FFFF, dark: 0x2627_2BFF)
        private static let defaultSecondarySurfaceColor = Color(assistantLight: 0xF1F2_F5FF, dark: 0x1F20_23FF)
        private static let defaultBorderColor = Color(assistantLight: 0xE3E5_EAFF, dark: 0x3A3B_40FF)
    #endif

    public init(
        accentColor: Color? = nil,
        surfaceColor: Color? = nil,
        secondarySurfaceColor: Color? = nil,
        borderColor: Color? = nil,
        composerCornerRadius: CGFloat = 18,
        composerSurfaceStyle: AssistantComposerSurfaceStyle = .standard
    ) {
        self.accentColor = accentColor ?? Self.defaultAccentColor
        #if os(macOS)
            self.surfaceColor = surfaceColor ?? Self.defaultSurfaceColor
            self.secondarySurfaceColor = secondarySurfaceColor ?? Self.defaultSecondarySurfaceColor
            self.borderColor = borderColor ?? Self.defaultBorderColor
        #else
            self.surfaceColor = surfaceColor ?? Color(.secondarySystemGroupedBackground)
            self.secondarySurfaceColor = secondarySurfaceColor ?? Color(.systemGroupedBackground)
            self.borderColor = borderColor ?? Color.primary.opacity(0.08)
        #endif
        self.composerCornerRadius = composerCornerRadius
        self.composerSurfaceStyle = composerSurfaceStyle
    }

    public static let `default` = AssistantTheme()

    /// Soft translucent fill tinted with `accentColor` for active pills and selected rows.
    public var accentFill: Color {
        accentColor.opacity(0.15)
    }

    /// Solid accent button/chip fill with high contrast for white foreground text.
    public var accentSolid: Color {
        accentColor
    }

    /// Calibrated semantic status colors matching Apple HIG design tokens.
    public static let successColor = Color(assistantLight: 0x24A1_48FF, dark: 0x34D1_58FF)
    public static let warningColor = Color(assistantLight: 0xA864_00FF, dark: 0xFFB3_40FF)
    public static let dangerColor = Color(assistantLight: 0xD930_25FF, dark: 0xFF69_61FF)
    public static let secondarySeriesColor = Color(assistantLight: 0x3B94_D6FF, dark: 0x6CBC_F2FF)
}

private struct AssistantThemeKey: EnvironmentKey {
    static let defaultValue = AssistantTheme.default
}

public extension EnvironmentValues {
    var assistantTheme: AssistantTheme {
        get { self[AssistantThemeKey.self] }
        set { self[AssistantThemeKey.self] = newValue }
    }
}

public extension View {
    func assistantTheme(_ theme: AssistantTheme) -> some View {
        environment(\.assistantTheme, theme)
    }
}

// MARK: - Shared Card Chrome & Surfaces

public struct AssistantCardBackground: View {
    @Environment(\.assistantTheme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    public var radius: CGFloat
    public var forceSolid: Bool
    public var showsShadow: Bool

    public init(radius: CGFloat = 18, forceSolid: Bool = false, showsShadow: Bool = true) {
        self.radius = radius
        self.forceSolid = forceSolid
        self.showsShadow = showsShadow
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        if !forceSolid, theme.composerSurfaceStyle == .frosted {
            shape
                .fill(.regularMaterial)
                .overlay(shape.fill(theme.surfaceColor.opacity(colorScheme == .dark ? 0.36 : 0.56)))
                .overlay(
                    shape.strokeBorder(
                        colorScheme == .dark ? Color.white.opacity(0.11) : Color.black.opacity(0.08),
                        lineWidth: 0.5
                    )
                )
        } else {
            shape
                .fill(theme.surfaceColor)
                .overlay(shape.strokeBorder(theme.borderColor, lineWidth: 0.5))
                .shadow(
                    color: showsShadow ? .black.opacity(colorScheme == .dark ? 0.22 : 0.05) : .clear,
                    radius: showsShadow ? 8 : 0,
                    x: 0,
                    y: showsShadow ? 3 : 0
                )
        }
    }
}

public struct AssistantComposerCardBackground: ViewModifier {
    @Environment(\.assistantTheme) private var theme
    let radius: CGFloat?

    public init(radius: CGFloat? = nil) {
        self.radius = radius
    }

    public func body(content: Content) -> some View {
        let effectiveRadius = radius ?? theme.composerCornerRadius
        content
            .clipShape(RoundedRectangle(cornerRadius: effectiveRadius, style: .continuous))
            .background(AssistantCardBackground(radius: effectiveRadius))
    }
}

public extension View {
    func assistantComposerCard(radius: CGFloat? = nil) -> some View {
        modifier(AssistantComposerCardBackground(radius: radius))
    }

    func assistantCard(padding: CGFloat = 16, radius: CGFloat = 18) -> some View {
        self
            .padding(padding)
            .background(AssistantCardBackground(radius: radius))
    }

    func assistantCardChrome(radius: CGFloat = 18) -> some View {
        clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .background(AssistantCardBackground(radius: radius))
    }
}

// MARK: - Section Typography & Hairline Dividers

/// Uppercase tracked section label (`11pt`, `0.44pt` tracking).
public struct AssistantCapsLabel: View {
    let text: String
    var color: Color

    public init(_ text: String, color: Color = .secondary) {
        self.text = text
        self.color = color
    }

    public var body: some View {
        Text(text)
            .textCase(.uppercase)
            .font(.system(size: 11, weight: .medium))
            .tracking(0.44)
            .foregroundStyle(color)
            .lineLimit(1)
    }
}

/// Crisp 1px divider using the active theme's border color.
public struct AssistantHairline: View {
    @Environment(\.assistantTheme) private var theme
    public let vertical: Bool

    public init(vertical: Bool = false) {
        self.vertical = vertical
    }

    public var body: some View {
        Rectangle()
            .fill(theme.borderColor)
            .frame(width: vertical ? 1 : nil, height: vertical ? nil : 1)
    }
}

// MARK: - Arrival Motion Modifiers

private struct AssistantRiseModifier: ViewModifier {
    let index: Int
    @State private var shown: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(index: Int, shown: Bool) {
        self.index = index
        _shown = State(initialValue: shown)
    }

    func body(content: Content) -> some View {
        content
            .opacity(shown ? 1 : 0)
            .offset(y: shown || reduceMotion ? 0 : 8)
            .onAppear {
                guard !shown else { return }
                withAnimation(.easeOut(duration: 0.28).delay(Double(min(index, 12)) * 0.025)) {
                    shown = true
                }
            }
    }
}

private struct AssistantPopModifier: ViewModifier {
    @State private var shown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .scaleEffect(shown || reduceMotion ? 1 : 0.72)
            .opacity(shown ? 1 : 0)
            .onAppear {
                withAnimation(.spring(response: 0.35, dampingFraction: 0.68)) {
                    shown = true
                }
            }
    }
}

public extension View {
    func assistantRise(_ index: Int = 0, enabled: Bool = true) -> some View {
        modifier(AssistantRiseModifier(index: index, shown: !enabled))
    }

    func assistantPop() -> some View {
        modifier(AssistantPopModifier())
    }
}

// MARK: - Pasteboard & Platform Helpers

public enum AssistantPasteboard {
    public static func copy(_ text: String) {
        #if os(macOS)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        #elseif canImport(UIKit)
            UIPasteboard.general.string = text
        #endif
    }

    public static func copyImage(_ pngData: Data) {
        #if os(macOS)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setData(pngData, forType: .png)
            if let image = NSImage(data: pngData) {
                NSPasteboard.general.writeObjects([image])
            }
        #elseif canImport(UIKit)
            if let image = UIImage(data: pngData) {
                UIPasteboard.general.image = image
            }
        #endif
    }
}

// MARK: - Apple Intelligence Symbol Compatibility

public enum AssistantSystemSymbols {
    public static var appleIntelligence: String {
        if #available(macOS 15.1, iOS 18.1, *) {
            return "apple.intelligence"
        }
        return "sparkles"
    }
}
