//
//  MonitorCards.swift
//  MachineStatusView
//
//  The cards of a server's monitor. Each card answers one question with one large
//  number, fluid telemetry motion, and subtle hover polish while showing only
//  real data read from the server's system tools.
//

import MachineStatus
import SwiftUI
import TamioDesign
import TamioModule

// MARK: - Card Polish Helpers

private struct MonitorCardPolishModifier: ViewModifier {
    var tint: Color = .rxAccent
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    func body(content: Content) -> some View {
        content
            .overlay {
                RoundedRectangle(cornerRadius: RX.Radius.card, style: .continuous)
                    .strokeBorder(
                        isHovered ? tint.opacity(0.32) : Color.clear,
                        lineWidth: 1
                    )
                    .allowsHitTesting(false)
            }
            .offset(y: isHovered && !reduceMotion ? -1.5 : 0)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: isHovered)
        #if os(macOS)
            .onHover { isHovered = $0 }
        #endif
    }
}

private extension View {
    func monitorCardPolish(tint: Color = .rxAccent) -> some View {
        modifier(MonitorCardPolishModifier(tint: tint))
    }
}

private struct MonitorCardIconTitle<Trailing: View>: View {
    let icon: String
    let tint: Color
    let title: String
    let trailing: Trailing

    init(_ title: String, icon: String, tint: Color = .rxAccent, @ViewBuilder trailing: () -> Trailing) {
        self.title = title
        self.icon = icon
        self.tint = tint
        self.trailing = trailing()
    }

    var body: some View {
        HStack(spacing: RX.Space.s2) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(tint)
                    .frame(width: 20, height: 20)
                    .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                CapsLabel(title)
            }
            Spacer(minLength: RX.Space.s2)
            trailing
        }
        .frame(minHeight: RX.controlHeight)
    }
}

private extension MonitorCardIconTitle where Trailing == EmptyView {
    init(_ title: String, icon: String, tint: Color = .rxAccent) {
        self.init(title, icon: icon, tint: tint) { EmptyView() }
    }
}

// MARK: - System

public struct SystemCard: View {
    @ObservedObject var session: MonitorSession

    public init(session: MonitorSession) {
        self.session = session
    }

    var system: ServerStatus.SystemInfo { session.status.system }

    private var loadState: (label: String, color: Color, ratio: Double) {
        let cores = Double(max(1, session.status.cores))
        let ratio = Double(system.load1) / cores
        if ratio >= 1.0 {
            return (String(localized: "High Load"), .rxDanger, ratio)
        }
        if ratio >= 0.7 {
            return (String(localized: "Busy"), .rxWarning, ratio)
        }
        return (String(localized: "Healthy"), .rxSuccess, ratio)
    }

    public var body: some View {
        let state = loadState
        let cores = Double(max(1, session.status.cores))
        VStack(alignment: .leading, spacing: 0) {
            MonitorCardIconTitle(String(localized: "Load"), icon: "gauge.with.dots.needle.33percent", tint: state.color) {
                HStack(spacing: 5) {
                    RXLivePulseDot(color: state.color, size: 6, isActive: session.phase == .connected)
                    Text(state.label)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(state.color)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(state.color.opacity(0.12), in: Capsule())
                .animation(.easeInOut(duration: 0.25), value: state.label)
            }
            MetricView(String(format: "%.2f", system.load1), unit: "1 min")
                .padding(.top, RX.Space.s1)

            UsageBar(
                fraction: min(1, Double(system.load1) / max(1, cores * 1.25)),
                color: state.color,
                height: 5
            )
            .padding(.top, RX.Space.s3)

            SubMetricRow([
                .init("5 min", value: String(format: "%.2f", system.load5)),
                .init("15 min", value: String(format: "%.2f", system.load15)),
                .init("Processes", value: "\(system.runningProcs)", unit: String(localized: "/ \(system.totalProcs) running")),
            ])
            .padding(.top, RX.Space.s4)
        }
        .rxCard()
        .monitorCardPolish(tint: state.color)
    }
}

// MARK: - Processor

public struct ProcessorCard: View {
    @ObservedObject var session: MonitorSession
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showCores = false

    public init(session: MonitorSession) {
        self.session = session
    }

    var processor: ServerStatus.ProcessorInfo { session.status.processor }

    var title: String {
        let count = processor.cores.count
        guard count > 0 else { return String(localized: "Processor") }
        return count == 1 ? String(localized: "Processor · 1 core") : String(localized: "Processor · \(count) cores")
    }

    public var body: some View {
        let summary = processor.summary
        let usedPercent = Double(summary.sumUsed)
        let ringColor = rxUsageColor(usedPercent, base: .rxAccent)
        VStack(alignment: .leading, spacing: 0) {
            MonitorCardIconTitle(title, icon: "cpu", tint: ringColor) {
                RXSegmented(selection: $showCores, options: [
                    .init(false, "Summary"),
                    .init(true, "Cores"),
                ], caps: false)
            }

            HStack(alignment: .center, spacing: RX.Space.s4) {
                MetricView(RXFormat.oneDecimal(usedPercent), unit: "%")
                Spacer(minLength: RX.Space.s2)
                RXRingGauge(
                    fraction: usedPercent / 100,
                    color: ringColor,
                    lineWidth: 4.5,
                    size: 44,
                    centerText: "\(Int(usedPercent.rounded()))%"
                )
            }
            .padding(.top, RX.Space.s1)

            Group {
                if showCores {
                    CoreGrid(cores: processor.cores)
                        .padding(.top, RX.Space.s4)
                        .transition(.opacity.combined(with: .scale(scale: 0.98, anchor: .top)))
                } else {
                    VStack(alignment: .leading, spacing: 0) {
                        UsageBar([
                            .init("User", Double(summary.sumUser) / 100, .rxAccent),
                            .init("System", Double(summary.sumSystem) / 100, .rxSeries2),
                            .init("IO wait", Double(summary.sumIOWait) / 100, .rxWarning),
                            .init("Nice", Double(summary.sumNice) / 100, .rxControlBorder),
                        ], height: 7)
                            .padding(.top, RX.Space.s3)
                        SubMetricRow([
                            .init("User", value: RXFormat.oneDecimal(Double(summary.sumUser)), unit: "%", swatch: .rxAccent),
                            .init("System", value: RXFormat.oneDecimal(Double(summary.sumSystem)), unit: "%", swatch: .rxSeries2),
                            .init("IO wait", value: RXFormat.oneDecimal(Double(summary.sumIOWait)), unit: "%", swatch: .rxWarning),
                            .init("Nice", value: RXFormat.oneDecimal(Double(summary.sumNice)), unit: "%", swatch: .rxControlBorder),
                        ])
                        .padding(.top, RX.Space.s5)
                    }
                    .transition(.opacity.combined(with: .scale(scale: 0.98, anchor: .top)))
                }
            }
            .animation(reduceMotion ? nil : .spring(response: 0.34, dampingFraction: 0.86), value: showCores)
        }
        .rxCard()
        .monitorCardPolish(tint: ringColor)
    }
}

/// Per-core usage tiles; eight per row, shrinking for large core counts.
public struct CoreGrid: View {
    let cores: [ServerStatus.ProcessPercentInfo]

    public init(cores: [ServerStatus.ProcessPercentInfo]) {
        self.cores = cores
    }

    public var body: some View {
        if cores.isEmpty {
            HelpText("No data")
        } else {
            let perRow = cores.count > 64 ? 16 : 8
            let tileHeight: CGFloat = cores.count > 64 ? 28 : 44
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: perRow), spacing: 6) {
                ForEach(Array(cores.enumerated()), id: \.offset) { index, core in
                    CoreTile(index: index, percent: Double(core.sumUsed), height: tileHeight)
                }
            }
        }
    }
}

// MARK: - Memory

public struct MemoryCard: View {
    @ObservedObject var session: MonitorSession
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showSwap = false

    public init(session: MonitorSession) {
        self.session = session
    }

    var memory: ServerStatus.MemoryInfo { session.status.memory }

    public var body: some View {
        let status = session.status
        let total = Double(memory.memTotal)
        let swapTotal = Double(memory.swapTotal)
        let swapUsed = max(0, swapTotal - Double(memory.swapFree))
        let swapPercent = swapTotal > 0 ? swapUsed / swapTotal * 100 : 0
        let activePercent = showSwap ? swapPercent : status.memoryUsedPercent
        let ringColor = rxUsageColor(activePercent, base: .rxSeries2)

        VStack(alignment: .leading, spacing: 0) {
            MonitorCardIconTitle(
                total > 0 ? String(localized: "Memory · \(kB(total))") : String(localized: "Memory"),
                icon: "memorychip",
                tint: ringColor
            ) {
                RXSegmented(selection: $showSwap, options: [
                    .init(false, "RAM"),
                    .init(true, "Swap"),
                ], caps: false)
            }

            HStack(alignment: .center, spacing: RX.Space.s4) {
                MetricView(
                    showSwap ? RXFormat.percent(swapPercent) : RXFormat.oneDecimal(status.memoryUsedPercent),
                    unit: "%"
                )
                Spacer(minLength: RX.Space.s2)
                RXRingGauge(
                    fraction: activePercent / 100,
                    color: ringColor,
                    lineWidth: 4.5,
                    size: 44,
                    centerText: "\(Int(activePercent.rounded()))%"
                )
            }
            .padding(.top, RX.Space.s1)

            Group {
                if showSwap {
                    VStack(alignment: .leading, spacing: 0) {
                        SplitBar([
                            (swapUsed, .rxAccent),
                            (max(0, swapTotal - swapUsed), .rxSurfaceSunken),
                        ])
                        .padding(.top, RX.Space.s3)
                        HStack(spacing: RX.Space.s4) {
                            LegendItem("Used", value: kB(swapUsed), color: .rxAccent)
                            LegendItem("Free", value: kB(Double(memory.swapFree)), color: .rxSurfaceSunken, outlined: true)
                        }
                        .padding(.top, RX.Space.s3)
                        if swapTotal <= 0 {
                            HelpText("No swap")
                                .padding(.top, RX.Space.s3)
                        }
                    }
                    .transition(.opacity.combined(with: .scale(scale: 0.98, anchor: .top)))
                } else {
                    VStack(alignment: .leading, spacing: 0) {
                        SplitBar([
                            (status.memoryUsedKB, .rxAccent),
                            (status.memoryCacheKB, .rxSeries2),
                            (Double(memory.memFree), .rxSurfaceSunken),
                        ])
                        .padding(.top, RX.Space.s3)
                        .accessibilityLabel(String(localized: "\(kB(status.memoryUsedKB)) used, \(kB(status.memoryCacheKB)) cache, \(kB(Double(memory.memFree))) free"))
                        FlowRow {
                            LegendItem("Used", value: kB(status.memoryUsedKB), color: .rxAccent)
                            LegendItem("Cache", value: kB(status.memoryCacheKB), color: .rxSeries2)
                            LegendItem("Free", value: kB(Double(memory.memFree)), color: .rxSurfaceSunken, outlined: true)
                        }
                        .padding(.top, RX.Space.s3)
                    }
                    .transition(.opacity.combined(with: .scale(scale: 0.98, anchor: .top)))
                }
            }
            .animation(reduceMotion ? nil : .spring(response: 0.34, dampingFraction: 0.86), value: showSwap)
        }
        .rxCard()
        .monitorCardPolish(tint: ringColor)
    }

    func kB(_ value: Double) -> String {
        RXFormat.bytesString(value * 1024)
    }
}

/// Wraps short items onto a second line when the card is narrow.
struct FlowRow<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: RX.Space.s4) { content }
            VStack(alignment: .leading, spacing: RX.Space.s2) { content }
        }
    }
}

// MARK: - Disks

public struct DiskCard: View {
    @ObservedObject var session: MonitorSession
    let limit: Int?

    public init(session: MonitorSession, limit: Int? = nil) {
        self.session = session
        self.limit = limit
    }

    public var body: some View {
        let elements = session.status.fileSystem.elements
        let shown = limit.map { Array(elements.prefix($0)) } ?? elements
        let maxPct = Double(elements.map(\.percent).max() ?? 0)
        let cardTint = rxUsageColor(maxPct, base: .rxAccent)
        VStack(alignment: .leading, spacing: 0) {
            MonitorCardIconTitle(String(localized: "Disks"), icon: "internaldrive", tint: cardTint)
            if shown.isEmpty {
                HelpText("No data")
                    .padding(.top, RX.Space.s2)
            } else {
                VStack(spacing: RX.Space.s2) {
                    ForEach(shown) { element in
                        UsageListRow(
                            name: element.mountPoint,
                            value: "\(RXFormat.percent(Double(element.percent)))%",
                            detail: String(localized: "\(element.used) of \(element.size)")
                        ) {
                            UsageBar(fraction: Double(element.percent) / 100, thresholds: true, height: 7)
                        }
                    }
                }
                .padding(.top, RX.Space.s2)
            }
        }
        .rxCard()
        .monitorCardPolish(tint: cardTint)
    }
}

/// A row of a usage list: monospaced name, bold value and detail, a bar underneath.
struct UsageListRow<Bar: View>: View {
    let name: String
    let value: String
    let detail: String
    var activeDotColor: Color?
    let bar: Bar

    @State private var isHovered = false

    init(
        name: String,
        value: String,
        detail: String,
        activeDotColor: Color? = nil,
        @ViewBuilder bar: () -> Bar
    ) {
        self.name = name
        self.value = value
        self.detail = detail
        self.activeDotColor = activeDotColor
        self.bar = bar()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: RX.Space.s2) {
                if let activeDotColor {
                    RXLivePulseDot(color: activeDotColor, size: 5, isActive: true)
                }
                Text(name)
                    .font(.rxCode)
                    .foregroundStyle(.rxInk)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(name)
                Spacer(minLength: RX.Space.s2)
                Text(value)
                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.rxInk)
                    .contentTransition(.numericText())
                if !detail.isEmpty {
                    Text("· \(detail)")
                        .font(.system(size: 12).monospacedDigit())
                        .foregroundStyle(.rxInkSecondary)
                        .contentTransition(.numericText())
                        .lineLimit(1)
                }
            }
            bar
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 5)
        .background(
            isHovered ? Color.rxRowHover.opacity(0.65) : Color.clear,
            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
        )
        .animation(.easeOut(duration: 0.14), value: isHovered)
        #if os(macOS)
            .onHover { isHovered = $0 }
        #endif
    }
}

// MARK: - Network

/// Receive or transmit rate with a smooth animated sparkline and hover scrubbing.
public struct ThroughputCard: View {
    public enum Direction {
        case receive
        case transmit
    }

    @ObservedObject var session: MonitorSession
    let direction: Direction
    let height: CGFloat

    @State private var hoveredIndex: Int?

    public init(session: MonitorSession, direction: Direction, height: CGFloat = 200) {
        self.session = session
        self.direction = direction
        self.height = height
    }

    public var body: some View {
        let isReceive = direction == .receive
        let tint: Color = isReceive ? .rxSeries2 : .rxAccent
        let samples = isReceive ? session.history.receive : session.history.transmit
        let current = Double(isReceive ? session.status.totalReceivePerSecond : session.status.totalTransmitPerSecond)
        let displayedValue: Double = {
            if let idx = hoveredIndex, idx >= 0, idx < samples.count {
                return samples[idx]
            }
            return current
        }()
        let peak = samples.max() ?? 0
        let rate = RXFormat.rate(displayedValue)

        VStack(alignment: .leading, spacing: 0) {
            MonitorCardIconTitle(
                isReceive ? String(localized: "Receive") : String(localized: "Transmit"),
                icon: isReceive ? "arrow.down.circle.fill" : "arrow.up.circle.fill",
                tint: tint
            ) {
                if let idx = hoveredIndex, idx < session.history.timestamps.count {
                    Text(session.history.timestamps[idx].formatted(date: .omitted, time: .standard))
                        .font(.rxAxis)
                        .foregroundStyle(tint)
                } else if peak > 0 {
                    HintText(String(localized: "peak \(RXFormat.rateString(peak))"))
                }
            }
            .padding(.horizontal, RX.Space.s4)
            .padding(.top, RX.Space.s4)

            MetricView(rate.value, unit: rate.unit)
                .padding(.horizontal, RX.Space.s4)
                .padding(.top, RX.Space.s1)

            Spacer(minLength: RX.Space.s2)

            ZStack(alignment: .bottomLeading) {
                Sparkline(
                    samples,
                    color: tint,
                    fill: isReceive ? .rxSeries2Fill : .rxAccentFill,
                    smooth: true,
                    showsLiveDot: true,
                    showsBaseline: true,
                    onHoverIndex: { hoveredIndex = $0 }
                )
                .frame(height: height * 0.44)

                if samples.count < 2 {
                    HStack(spacing: 5) {
                        RXLivePulseDot(color: tint, size: 5, isActive: session.phase == .connected)
                        Text(String(localized: "Collecting live samples…"))
                            .font(.rxAxis)
                            .foregroundStyle(.rxInkTertiary)
                    }
                    .padding(.horizontal, RX.Space.s4)
                    .padding(.bottom, 12)
                }
            }
        }
        .frame(height: height)
        .rxCardChrome()
        .monitorCardPolish(tint: tint)
    }
}

public struct NetworkCard: View {
    @ObservedObject var session: MonitorSession

    public init(session: MonitorSession) {
        self.session = session
    }

    public var body: some View {
        let elements = session.status.network.elements.sorted { ($0.rxBytesPerSec + $0.txBytesPerSec) > ($1.rxBytesPerSec + $1.txBytesPerSec) }
        let peak = Double(max(1, elements.map { max($0.rxBytesPerSec, $0.txBytesPerSec) }.max() ?? 1))
        VStack(alignment: .leading, spacing: 0) {
            // Totals live in the Receive and Transmit cards beside this one.
            MonitorCardIconTitle(String(localized: "Network"), icon: "network", tint: .rxSeries2)
            if elements.isEmpty {
                HelpText("No data")
                    .padding(.top, RX.Space.s2)
            } else {
                VStack(spacing: RX.Space.s2) {
                    ForEach(elements) { element in
                        let isActive = element.rxBytesPerSec > 0 || element.txBytesPerSec > 0
                        UsageListRow(
                            name: element.device,
                            value: "↓ \(RXFormat.rateString(Double(element.rxBytesPerSec)))",
                            detail: "↑ \(RXFormat.rateString(Double(element.txBytesPerSec)))",
                            activeDotColor: isActive ? .rxSuccess : nil
                        ) {
                            UsageBar([
                                .init("Receive", Double(element.rxBytesPerSec) / peak / 2, .rxSeries2),
                                .init("Transmit", Double(element.txBytesPerSec) / peak / 2, .rxAccent),
                            ], height: 7)
                        }
                    }
                }
                .padding(.top, RX.Space.s2)
            }
        }
        .rxCard()
        .monitorCardPolish(tint: .rxSeries2)
    }
}

// MARK: - Graphics

/// One row per GPU from nvidia-smi. Hidden when the server has no GPU.
public struct GraphicsCard: View {
    @ObservedObject var session: MonitorSession

    public init(session: MonitorSession) {
        self.session = session
    }

    public var body: some View {
        if let graphics = session.status.graphics, !graphics.units.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                MonitorCardIconTitle(
                    graphics.units.count == 1 ? String(localized: "Graphics · 1 GPU") : String(localized: "Graphics · \(graphics.units.count) GPUs"),
                    icon: "display",
                    tint: .rxAccent
                ) {
                    HintText(String(localized: "Driver \(graphics.version)"))
                }
                VStack(spacing: RX.Space.s4) {
                    ForEach(graphics.units) { unit in
                        GPURow(unit: unit)
                    }
                }
                .padding(.top, RX.Space.s2)
            }
            .rxCard()
            .monitorCardPolish(tint: .rxAccent)
        }
    }
}

struct GPURow: View {
    let unit: ServerStatus.SingleGraphicsInfo

    var body: some View {
        let utilisation = Double(unit.utilization.gpu_util)
        let vram = unit.memory.total > 0 ? Double(unit.memory.used / unit.memory.total) * 100 : 0
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: RX.Space.s2) {
                Text(unit.name)
                    .font(.rxBodyStrong)
                    .foregroundStyle(.rxInk)
                    .lineLimit(1)
                Spacer(minLength: RX.Space.s2)
                Text(String(localized: "Fan \(unit.fan_speed)"))
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(.rxInkSecondary)
                    .contentTransition(.numericText())
                    .lineLimit(1)
            }
            labeledBar("GPU", percent: utilisation, color: .rxAccent)
            labeledBar("VRAM", percent: vram, color: .rxSeries2)
            if !unit.vbios_version.isEmpty {
                HintText(String(localized: "vbios \(unit.vbios_version)"))
            }
        }
    }

    func labeledBar(_ title: LocalizedStringKey, percent: Double, color: Color) -> some View {
        HStack(spacing: RX.Space.s2) {
            CapsLabel(title)
                .frame(width: 40, alignment: .leading)
            UsageBar(fraction: percent / 100, color: color, thresholds: true, height: 7)
            Text("\(RXFormat.percent(percent))%")
                .font(.system(size: 12, weight: .semibold).monospacedDigit())
                .foregroundStyle(.rxInk)
                .contentTransition(.numericText())
                .frame(width: 40, alignment: .trailing)
        }
    }
}
