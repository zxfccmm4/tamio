//
//  Charts.swift
//  TamioDesign
//
//  Usage bars, split bars, legends, smooth sparklines, ring gauges, live pulse
//  indicators and core tiles.
//

import SwiftUI

/// Usage color for disks and VRAM: `warning` at 75%, `danger` at 90%.
public func rxUsageColor(_ percent: Double, base: Color = .rxAccent) -> Color {
    if percent >= 90 { return .rxDanger }
    if percent >= 75 { return .rxWarning }
    return base
}

/// Animated live status dot with a subtle breathing halo when active.
public struct RXLivePulseDot: View {
    let color: Color
    let size: CGFloat
    let isActive: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulsing = false

    public init(color: Color, size: CGFloat = 7, isActive: Bool = true) {
        self.color = color
        self.size = size
        self.isActive = isActive
    }

    public var body: some View {
        ZStack {
            if isActive, !reduceMotion {
                Circle()
                    .fill(color.opacity(0.32))
                    .frame(width: size * 2.1, height: size * 2.1)
                    .scaleEffect(pulsing ? 1.15 : 0.65)
                    .opacity(pulsing ? 0.0 : 0.78)
                    .onAppear {
                        withAnimation(.easeOut(duration: 1.8).repeatForever(autoreverses: false)) {
                            pulsing = true
                        }
                    }
                    .onDisappear { pulsing = false }
            }
            Circle()
                .fill(color)
                .frame(width: size, height: size)
        }
        .frame(width: size * 1.6, height: size * 1.6)
    }
}

/// Circular animated gauge for CPU / Memory / Disk telemetry cards.
public struct RXRingGauge: View {
    let fraction: Double
    let color: Color
    let lineWidth: CGFloat
    let size: CGFloat
    let centerText: String?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(
        fraction: Double,
        color: Color = .rxAccent,
        lineWidth: CGFloat = 4.5,
        size: CGFloat = 44,
        centerText: String? = nil
    ) {
        self.fraction = fraction
        self.color = color
        self.lineWidth = lineWidth
        self.size = size
        self.centerText = centerText
    }

    public var body: some View {
        let clamped = max(0, min(1, fraction.isFinite ? fraction : 0))
        ZStack {
            Circle()
                .stroke(Color.rxSurfaceSunken, lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: max(clamped > 0.004 ? 0.02 : 0, clamped))
                .stroke(
                    AngularGradient(
                        colors: [color.opacity(0.72), color],
                        center: .center,
                        startAngle: .degrees(0),
                        endAngle: .degrees(360)
                    ),
                    style: StrokeStyle(lineWidth: lineWidth, lineCap: .round)
                )
                .rotationEffect(.degrees(-90))
                .animation(reduceMotion ? nil : .spring(response: 0.45, dampingFraction: 0.85), value: clamped)

            if let centerText {
                Text(centerText)
                    .font(.system(size: max(9, size * 0.25), weight: .semibold).monospacedDigit())
                    .foregroundStyle(.rxInk)
                    .contentTransition(.numericText())
            }
        }
        .frame(width: size, height: size)
    }
}

/// A 6pt rounded track on `surface-sunken` with one or more segments.
public struct UsageBar: View {
    public struct Segment: Identifiable {
        /// Stable across rebuilds as long as a bar's segments keep their
        /// labels; one bar must not repeat a label.
        public var id: String { label }
        let label: String
        let fraction: Double
        let color: Color

        public init(_ label: String = "value", _ fraction: Double, _ color: Color) {
            self.label = label
            self.fraction = fraction
            self.color = color
        }
    }

    let segments: [Segment]
    let height: CGFloat

    public init(_ segments: [Segment], height: CGFloat = 6) {
        self.segments = segments
        self.height = height
    }

    /// A single-value bar; pass `thresholds` to turn it `warning` / `danger` past 75% / 90%.
    public init(fraction: Double, color: Color = .rxAccent, thresholds: Bool = false, height: CGFloat = 6) {
        let clamped = max(0, min(1, fraction.isFinite ? fraction : 0))
        let tint = thresholds ? rxUsageColor(clamped * 100, base: color) : color
        segments = [Segment("value", clamped, tint)]
        self.height = height
    }

    public var body: some View {
        let barHeight = height
        let items = segments
        Canvas(opaque: false, rendersAsynchronously: false) { context, size in
            guard size.width > 0, size.height > 0 else { return }
            let trackRect = CGRect(origin: .zero, size: size)
            let trackPath = Path(roundedRect: trackRect, cornerRadius: size.height * 0.5)
            context.fill(trackPath, with: .color(.rxSurfaceSunken))

            context.clip(to: trackPath)
            var cursorX: CGFloat = 0
            for segment in items {
                let fraction = max(0, min(1, segment.fraction.isFinite ? segment.fraction : 0))
                let width = size.width * fraction - 2
                // Segments thinner than the bar is tall read as dots; leave them out.
                if width >= barHeight {
                    let rect = CGRect(x: cursorX, y: 0, width: width, height: size.height)
                    let segPath = Path(roundedRect: rect, cornerRadius: size.height * 0.5)
                    let gradient = Gradient(colors: [segment.color.opacity(0.84), segment.color])
                    context.fill(
                        segPath,
                        with: .linearGradient(
                            gradient,
                            startPoint: CGPoint(x: rect.minX, y: rect.midY),
                            endPoint: CGPoint(x: rect.maxX, y: rect.midY)
                        )
                    )
                    cursorX += width + 2
                }
            }
        }
        .frame(height: height)
    }
}

/// Segmented 20pt bar (memory used / cache / free).
public struct SplitBar: View {
    let parts: [(value: Double, color: Color)]

    public init(_ parts: [(value: Double, color: Color)]) {
        self.parts = parts
    }

    public var body: some View {
        let items = parts
        Canvas(opaque: false, rendersAsynchronously: false) { context, size in
            guard size.width > 0, size.height > 0 else { return }
            let total = max(items.map { max(0, $0.value) }.reduce(0, +), 0.0001)
            let gaps = CGFloat(max(0, items.count - 1)) * 4
            let usableWidth = max(0, size.width - gaps)
            var cursorX: CGFloat = 0
            for part in items {
                let width = usableWidth * CGFloat(max(0, part.value) / total)
                if width >= 2 {
                    let radius: CGFloat = width < 8 ? 1 : RX.Radius.sm
                    let rect = CGRect(x: cursorX, y: 0, width: width, height: size.height)
                    let path = Path(roundedRect: rect, cornerRadius: radius, style: .continuous)
                    let gradient = Gradient(colors: [part.color.opacity(0.95), part.color.opacity(0.78)])
                    context.fill(
                        path,
                        with: .linearGradient(
                            gradient,
                            startPoint: CGPoint(x: rect.midX, y: rect.minY),
                            endPoint: CGPoint(x: rect.midX, y: rect.maxY)
                        )
                    )
                    context.stroke(path, with: .color(Color.white.opacity(0.10)), lineWidth: 0.5)
                    cursorX += width + 4
                }
            }
        }
        .frame(height: 20)
    }
}

/// Legend entry: swatch, name, bold value.
public struct LegendItem: View {
    let title: Text
    let value: String
    let color: Color
    let outlined: Bool

    public init(_ title: LocalizedStringKey, value: String, color: Color, outlined: Bool = false) {
        self.title = Text(title)
        self.value = value
        self.color = color
        self.outlined = outlined
    }

    @_disfavoredOverload
    public init(_ title: some StringProtocol, value: String, color: Color, outlined: Bool = false) {
        self.title = Text(verbatim: String(title))
        self.value = value
        self.color = color
        self.outlined = outlined
    }

    public var body: some View {
        HStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(color)
                .overlay(
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .strokeBorder(outlined ? Color.rxControlBorder : .clear, lineWidth: 1)
                )
                .frame(width: 8, height: 8)
            title
                .foregroundStyle(.rxInkSecondary)
            Text(verbatim: value)
                .fontWeight(.semibold)
                .monospacedDigit()
                .foregroundStyle(.rxInk)
                .contentTransition(.numericText())
        }
        .font(.system(size: 12))
        .lineLimit(1)
    }
}

/// Smooth curved sparkline with vertical gradient fill, optional live pulsing tip,
/// subtle baseline while sampling warms up, and macOS hover scrubbing.
public struct Sparkline: View {
    let values: [Double]
    let maxValue: Double?
    let color: Color
    let fill: Color
    let smooth: Bool
    let showsLiveDot: Bool
    let showsBaseline: Bool
    let onHoverIndex: ((Int?) -> Void)?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hoveredIndex: Int?
    #if os(macOS)
        @State private var hoverWidth: CGFloat = 0
    #endif

    public init(
        _ values: [Double],
        maxValue: Double? = nil,
        color: Color = .rxAccent,
        fill: Color = .rxAccentFill,
        smooth: Bool = true,
        showsLiveDot: Bool = false,
        showsBaseline: Bool = false,
        onHoverIndex: ((Int?) -> Void)? = nil
    ) {
        self.values = values
        self.maxValue = maxValue
        self.color = color
        self.fill = fill
        self.smooth = smooth
        self.showsLiveDot = showsLiveDot
        self.showsBaseline = showsBaseline
        self.onHoverIndex = onHoverIndex
    }

    public var body: some View {
        let hovered = hoveredIndex
        let strokeColor = color
        let showBase = showsBaseline
        let showDot = showsLiveDot

        Canvas(opaque: false, rendersAsynchronously: false) { context, size in
            guard size.width > 0, size.height > 0 else { return }
            let points = makePoints(in: size)

            if showBase {
                var mid = Path()
                let midY = size.height * 0.5
                mid.move(to: CGPoint(x: 0, y: midY))
                mid.addLine(to: CGPoint(x: size.width, y: midY))
                context.stroke(mid, with: .color(Color.rxHairline.opacity(0.45)), style: StrokeStyle(lineWidth: 0.75, dash: [3, 4]))
            }

            if points.count > 1 {
                let area = areaPath(points: points, height: size.height)
                context.fill(
                    area,
                    with: .linearGradient(
                        Gradient(colors: [strokeColor.opacity(0.28), strokeColor.opacity(0.02)]),
                        startPoint: CGPoint(x: 0, y: 0),
                        endPoint: CGPoint(x: 0, y: size.height)
                    )
                )

                let line = linePath(points: points)
                context.stroke(
                    line,
                    with: .color(strokeColor),
                    style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round)
                )

                if let idx = hovered, idx >= 0, idx < points.count {
                    let pt = points[idx]
                    var guide = Path()
                    guide.move(to: CGPoint(x: pt.x, y: 2))
                    guide.addLine(to: CGPoint(x: pt.x, y: size.height))
                    context.stroke(guide, with: .color(strokeColor.opacity(0.45)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))

                    let dotRect = CGRect(x: pt.x - 3.5, y: pt.y - 3.5, width: 7, height: 7)
                    let dotPath = Path(ellipseIn: dotRect)
                    context.fill(dotPath, with: .color(strokeColor))
                    context.stroke(dotPath, with: .color(.white), lineWidth: 1.5)
                } else if showDot, let last = points.last {
                    let x = min(size.width - 4, last.x)
                    let y = last.y
                    let halo = Path(ellipseIn: CGRect(x: x - 5.5, y: y - 5.5, width: 11, height: 11))
                    context.fill(halo, with: .color(strokeColor.opacity(0.24)))
                    let dot = Path(ellipseIn: CGRect(x: x - 3, y: y - 3, width: 6, height: 6))
                    context.fill(dot, with: .color(strokeColor))
                    context.stroke(dot, with: .color(Color.white.opacity(0.85)), lineWidth: 1)
                }
            } else if showBase {
                var resting = Path()
                let y = size.height - 6
                resting.move(to: CGPoint(x: 0, y: y))
                resting.addLine(to: CGPoint(x: size.width, y: y))
                context.stroke(resting, with: .color(strokeColor.opacity(0.28)), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: [4, 5]))
            }
        }
        #if os(macOS)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { w in
            if abs(w - hoverWidth) > 1 { hoverWidth = w }
        }
        .contentShape(Rectangle())
        .onContinuousHover { phase in
            guard onHoverIndex != nil, values.count > 1, hoverWidth > 0 else { return }
            switch phase {
            case let .active(location):
                let clampedX = max(0, min(hoverWidth, location.x))
                let rawIndex = Int(round((clampedX / hoverWidth) * CGFloat(values.count - 1)))
                let safeIndex = max(0, min(values.count - 1, rawIndex))
                if hoveredIndex != safeIndex {
                    hoveredIndex = safeIndex
                    onHoverIndex?(safeIndex)
                }
            case .ended:
                if hoveredIndex != nil {
                    hoveredIndex = nil
                    onHoverIndex?(nil)
                }
            }
        }
        #endif
        .accessibilityHidden(true)
    }

    private func makePoints(in size: CGSize) -> [CGPoint] {
        guard values.count > 1, size.width > 0, size.height > 0 else { return [] }
        let top = max(maxValue ?? (values.max() ?? 1), 0.0001) * (maxValue == nil ? 1.15 : 1)
        let insetX: CGFloat = showsLiveDot ? 4 : 0
        let usableWidth = max(1, size.width - insetX * 2)
        let step = usableWidth / CGFloat(values.count - 1)
        return values.enumerated().map { index, value in
            let ratio = max(0, min(1, value / top))
            return CGPoint(
                x: insetX + CGFloat(index) * step,
                y: size.height - 4 - (size.height - 10) * CGFloat(ratio)
            )
        }
    }

    private func linePath(points: [CGPoint]) -> Path {
        Path { path in
            guard let first = points.first else { return }
            path.move(to: first)
            if !smooth || points.count < 3 {
                points.dropFirst().forEach { path.addLine(to: $0) }
                return
            }
            for i in 1 ..< points.count {
                let prev = points[i - 1]
                let curr = points[i]
                let midX = (prev.x + curr.x) * 0.5
                path.addCurve(
                    to: curr,
                    control1: CGPoint(x: midX, y: prev.y),
                    control2: CGPoint(x: midX, y: curr.y)
                )
            }
        }
    }

    private func areaPath(points: [CGPoint], height: CGFloat) -> Path {
        Path { path in
            guard let first = points.first, let last = points.last else { return }
            path.move(to: CGPoint(x: first.x, y: height))
            path.addLine(to: first)
            if !smooth || points.count < 3 {
                points.dropFirst().forEach { path.addLine(to: $0) }
            } else {
                for i in 1 ..< points.count {
                    let prev = points[i - 1]
                    let curr = points[i]
                    let midX = (prev.x + curr.x) * 0.5
                    path.addCurve(
                        to: curr,
                        control1: CGPoint(x: midX, y: prev.y),
                        control2: CGPoint(x: midX, y: curr.y)
                    )
                }
            }
            path.addLine(to: CGPoint(x: last.x, y: height))
            path.closeSubpath()
        }
    }
}

/// A per-core tile: index top-left, percent top-right, fill height = usage.
public struct CoreTile: View {
    let index: Int
    let percent: Double
    let height: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    public init(index: Int, percent: Double, height: CGFloat = 44) {
        self.index = index
        self.percent = percent
        self.height = height
    }

    public var body: some View {
        let fraction = max(0, min(1, percent / 100))
        let tint = rxUsageColor(percent)
        ZStack(alignment: .bottom) {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.rxSurfaceSunken)
            Rectangle()
                .fill(
                    LinearGradient(
                        colors: [tint.opacity(0.92), tint.opacity(0.68)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .frame(height: height * CGFloat(fraction))
        }
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(isHovered ? tint.opacity(0.65) : Color.rxHairline.opacity(0.35), lineWidth: isHovered ? 1.0 : 0.5)
        )
        .overlay(alignment: .top) {
            HStack {
                Text("\(index)")
                Spacer(minLength: 0)
                Text(RXFormat.percent(percent))
                    .contentTransition(.numericText())
            }
            .font(.system(size: 9, weight: .medium).monospacedDigit())
            .foregroundStyle(fraction > 0.7 ? Color.white : Color.rxInkSecondary)
            .padding(.horizontal, 5)
            .padding(.top, 4)
        }
        .frame(height: height)
        .scaleEffect(isHovered ? 1.03 : 1.0)
        .animation(reduceMotion ? nil : .spring(response: 0.36, dampingFraction: 0.84), value: percent)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isHovered)
        #if os(macOS)
            .onHover { isHovered = $0 }
        #endif
            .accessibilityElement()
            .accessibilityLabel("Core \(index), \(RXFormat.percent(percent)) percent")
    }
}

/// 4pt `accent` progress bar.
public struct RXProgressBar: View {
    let fraction: Double
    public init(_ fraction: Double) { self.fraction = fraction }
    public var body: some View {
        UsageBar(fraction: fraction, height: 4)
    }
}
