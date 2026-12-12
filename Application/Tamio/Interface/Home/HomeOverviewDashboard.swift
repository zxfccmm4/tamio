//
//  HomeOverviewDashboard.swift
//  Tamio (macOS)
//
//  Native Apple-styled Fleet Overview Dashboard optionally shown above the
//  Home server cards:
//  - 4 crisp KPI summary tiles (Online Nodes, Fleet CPU, Fleet Memory, Regions)
//  - Native Apple MapKit 3D Globe / Flat Map switcher with geodesic arcs & region focus
//  - Aggregated Live Network Swift Charts view with hover inspection & click-to-pin
//

import Charts
import Combine
import MachineStatus
import MachineStatusView
import SwiftUI
import TamioDesign
import TamioModule

// Shared `HomeFleetOverviewModel` lives in `MachineStatusView`.

// MARK: - Native Apple Fleet Overview Dashboard

struct HomeOverviewDashboard: View {
    static let enabledKey = "sb.moe.tamio.homeOverviewDashboardEnabled"

    let machines: [RDMachine]
    let fleetSize: Int
    let sessions: [MonitorSession]
    let onHide: () -> Void

    @StateObject private var model = HomeFleetOverviewModel()
    @Environment(\.scenePhase) private var scenePhase

    @State private var inViewport = true
    @State private var containerWidth: CGFloat = 1000

    private var latest: HomeFleetOverviewModel.Snapshot? { model.snapshots.last }
    private var isVisible: Bool { inViewport && scenePhase == .active }
    private var isLargeFleet: Bool { fleetSize > 20 }

    var body: some View {
        if #available(macOS 15.0, *) {
            dashboard.onScrollVisibilityChange(threshold: 0.05) { inViewport = $0 }
        } else {
            dashboard
        }
    }

    private var dashboard: some View {
        let wideKPI = containerWidth >= 820
        let wideRow2 = containerWidth >= 840
        return VStack(alignment: .leading, spacing: 12) {
            // Row 1: 4 Clean Native KPI Cards (single branch avoids ViewThatFits double-building)
            if wideKPI {
                HStack(spacing: 12) {
                    onlineNodesCard
                    avgCPUCard
                    memoryUsageCard
                    regionsCard
                }
            } else {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                    onlineNodesCard
                    avgCPUCard
                    memoryUsageCard
                    regionsCard
                }
            }

            // Row 2: Isolated child cards so chart hover / globe selection never invalidate the KPI row
            if wideRow2 {
                HStack(alignment: .top, spacing: 12) {
                    MacNodeDistributionCard(regions: model.regions, isVisible: isVisible, isLargeFleet: isLargeFleet)
                        .frame(maxWidth: .infinity)
                    MacLiveNetworkCard(model: model)
                        .frame(maxWidth: .infinity)
                }
            } else {
                VStack(spacing: 12) {
                    MacNodeDistributionCard(regions: model.regions, isVisible: isVisible, isLargeFleet: isLargeFleet)
                    MacLiveNetworkCard(model: model)
                }
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
            if width > 10, abs(width - containerWidth) > 2 {
                containerWidth = width
            }
        }
        .onChange(of: machines, initial: true) { _, _ in
            model.bind(machines: machines, sessions: sessions)
        }
        .onChange(of: Set(sessions.map(\.id))) { _, _ in
            model.bind(machines: machines, sessions: sessions)
        }
        .task(id: isVisible) {
            if isVisible { await model.sampleWhileVisible() }
        }
    }

    // MARK: - KPI 1: Online Nodes

    private var onlineNodesCard: some View {
        let total = machines.count
        let online = min(total, latest?.onlineCount ?? 0)
        let allOnline = total > 0 && online == total
        let statusTint: Color = allOnline ? .rxSuccess : (online > 0 ? .rxWarning : .rxDanger)
        let ratio = total > 0 ? Double(online) / Double(total) : 0

        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                CapsLabel("Online Nodes")
                Spacer(minLength: 4)
                HStack(spacing: 4) {
                    RXLivePulseDot(color: statusTint, size: 6, isActive: false)
                    Text(allOnline
                        ? String(localized: "All Online")
                        : (online > 0 ? String(localized: "\(total - online) Offline") : String(localized: "Offline")))
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(statusTint)
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 2.5)
                .background(statusTint.opacity(0.12), in: Capsule())
            }

            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text("\(online)")
                    .font(.system(size: 26, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.rxInk)
                    .contentTransition(.numericText())
                Text("/ \(total)")
                    .font(.system(size: 14, weight: .medium).monospacedDigit())
                    .foregroundStyle(.rxInkTertiary)
            }
            .padding(.top, 6)

            Spacer(minLength: 8)

            MacHeartbeatCaption(lastHeartbeatAt: model.lastHeartbeatAt, sampledAt: latest?.timestamp)
                .padding(.bottom, 6)

            UsageBar(fraction: ratio, color: statusTint, height: 5)
        }
        .frame(maxWidth: .infinity, minHeight: 112, alignment: .topLeading)
        .rxCard()
        .rxRise(0)
    }

    // MARK: - KPI 2: Fleet CPU

    private var avgCPUCard: some View {
        let cpu = latest?.avgCPU ?? 0
        let cores = latest?.totalCores ?? 0
        let series = model.snapshots.suffix(24).map(\.avgCPU)
        let tint = rxUsageColor(cpu, base: .rxAccent)

        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                CapsLabel("Average CPU")
                Spacer(minLength: 4)
                if cores > 0 {
                    Text(String(localized: "\(cores) cores"))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.rxInkTertiary)
                }
            }

            MetricView(RXFormat.oneDecimal(cpu), unit: "%", size: .xl)
                .padding(.top, 4)

            Spacer(minLength: 6)

            Sparkline(
                series,
                maxValue: 100,
                color: tint,
                smooth: true,
                showsLiveDot: true,
                showsBaseline: true
            )
            .frame(height: 24)
        }
        .frame(maxWidth: .infinity, minHeight: 112, alignment: .topLeading)
        .rxCard()
        .rxRise(1)
    }

    // MARK: - KPI 3: Fleet Memory

    private var memoryUsageCard: some View {
        let memPct = latest?.memoryPercent ?? 0
        let usedStr = ShortBytes.string(latest?.memoryUsedBytes ?? 0)
        let totalStr = ShortBytes.string(latest?.memoryTotalBytes ?? 0)
        let series = model.snapshots.suffix(24).map(\.memoryPercent)
        let tint = rxUsageColor(memPct, base: .rxSeries2)

        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                CapsLabel("Memory Usage")
                Spacer(minLength: 4)
                if (latest?.memoryTotalBytes ?? 0) > 0 {
                    Text("\(usedStr) / \(totalStr)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.rxInkTertiary)
                }
            }

            MetricView(RXFormat.oneDecimal(memPct), unit: "%", size: .xl)
                .padding(.top, 4)

            Spacer(minLength: 6)

            Sparkline(
                series,
                maxValue: 100,
                color: tint,
                smooth: true,
                showsLiveDot: true,
                showsBaseline: true
            )
            .frame(height: 24)
        }
        .frame(maxWidth: .infinity, minHeight: 112, alignment: .topLeading)
        .rxCard()
        .rxRise(2)
    }

    // MARK: - KPI 4: Regions

    private var regionsCard: some View {
        let regionCount = model.regions.count
        let onlineRegions = model.regions.filter(\.hasOnline).count

        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                CapsLabel("Regions")
                Spacer(minLength: 4)
                Text(String(localized: "\(onlineRegions) active"))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.rxInkTertiary)
            }

            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text("\(regionCount)")
                    .font(.system(size: 26, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.rxInk)
                    .contentTransition(.numericText())
                Text(regionCount == 1 ? String(localized: "region") : String(localized: "regions"))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.rxInkSecondary)
            }
            .padding(.top, 6)

            Spacer(minLength: 8)

            if !model.regions.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(model.regions) { region in
                            HStack(spacing: 3) {
                                Text(region.flag)
                                    .font(.caption)
                                Text(region.code)
                                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(region.hasOnline ? .rxInk : .rxInkTertiary)
                            }
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2.5)
                            .background(Color.rxSurfaceSunken, in: Capsule())
                        }
                    }
                }
            } else {
                Text(String(localized: "No region labels"))
                    .font(.caption2)
                    .foregroundStyle(.rxInkTertiary)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 112, alignment: .topLeading)
        .rxCard()
        .rxRise(3)
    }
}

// MARK: - Isolated Node Distribution Card

private struct MacNodeDistributionCard: View {
    let regions: [FleetRegionSummary]
    let isVisible: Bool
    let isLargeFleet: Bool

    @AppStorage(HomeGlobeStyle.storageKey) private var globeStyleRaw: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @State private var selectedRegionCode: String?
    @State private var globeResetToken = 0

    private var globeStyle: HomeGlobeStyle {
        globeStyleRaw.flatMap(HomeGlobeStyle.init(rawValue:)) ?? (isLargeFleet ? .map : .globe)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: globeStyle == .globe ? "globe.asia.australia.fill" : "map.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.rxSeries2)
                        .frame(width: 20, height: 20)
                        .background(Color.rxSeries2.opacity(0.12), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    CapsLabel("Node Distribution")
                }

                Spacer(minLength: 6)

                if selectedRegionCode != nil {
                    Button {
                        withAnimation(reduceMotion ? nil : .snappy(duration: 0.22)) {
                            selectedRegionCode = nil
                            globeResetToken += 1
                        }
                    } label: {
                        Image(systemName: "arrow.counterclockwise")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(.rxInkSecondary)
                            .frame(width: 24, height: 22)
                            .background(Color.rxSurfaceSunken, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .help(String(localized: "Reset Globe View"))
                }

                RXSegmented(
                    selection: Binding(
                        get: { globeStyle },
                        set: { globeStyleRaw = $0.rawValue }
                    ),
                    options: [
                        .init(.globe, "3D Globe"),
                        .init(.map, "Map"),
                    ],
                    caps: false
                )
            }

            HomeGlobeMapView(
                regions: regions,
                style: globeStyle,
                selectedRegionCode: selectedRegionCode,
                resetToken: globeResetToken,
                isVisible: isVisible,
                usesOnDemandGlobe: isLargeFleet
            ) { code in
                withAnimation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.85)) {
                    selectedRegionCode = (selectedRegionCode == code) ? nil : code
                }
            }
            .equatable()
            .frame(height: 242)

            // Compact clickable region pills under the map
            if !regions.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(regions) { region in
                            let selected = region.code == selectedRegionCode
                            Button {
                                withAnimation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.85)) {
                                    selectedRegionCode = selected ? nil : region.code
                                }
                            } label: {
                                HStack(spacing: 5) {
                                    Circle()
                                        .fill(region.hasOnline ? Color.rxSeries2 : Color.secondary.opacity(0.45))
                                        .frame(width: 6, height: 6)
                                    Text(region.flag)
                                        .font(.caption2)
                                    Text(region.displayName)
                                        .font(.caption.weight(selected ? .semibold : .medium))
                                        .foregroundStyle(selected ? .rxInk : .rxInkSecondary)
                                    Text("\(region.onlineCount)/\(region.totalCount)")
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.rxInkTertiary)
                                }
                                .padding(.horizontal, 9)
                                .padding(.vertical, 5)
                                .background(
                                    selected
                                        ? Color.rxSeries2.opacity(colorScheme == .dark ? 0.18 : 0.12)
                                        : Color.rxSurfaceSunken.opacity(0.7),
                                    in: Capsule()
                                )
                                .overlay(
                                    Capsule().strokeBorder(
                                        selected ? Color.rxSeries2.opacity(0.55) : Color.rxHairline,
                                        lineWidth: selected ? 1.0 : 0.5
                                    )
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            } else {
                Text(String(localized: "Prefix server names with a country code like JP, SG, HK, or US to plot them on the globe."))
                    .font(.caption2)
                    .foregroundStyle(.rxInkTertiary)
            }
        }
        .frame(minHeight: 332, alignment: .topLeading)
        .rxCard()
        .rxRise(4)
    }
}

// MARK: - Isolated Live Network Card

private struct MacLiveNetworkCard: View {
    @ObservedObject var model: HomeFleetOverviewModel

    @State private var timeWindow: HomeFleetOverviewModel.TimeWindow = .seconds60
    @State private var hoveredNetworkDate: Date?
    @State private var pinnedNetworkSnapshotID: Int?

    var body: some View {
        let series = model.snapshots(in: timeWindow)
        let activeSnap: HomeFleetOverviewModel.Snapshot? = {
            if let pinnedID = pinnedNetworkSnapshotID, let hit = series.first(where: { $0.id == pinnedID }) {
                return hit
            }
            if let date = hoveredNetworkDate {
                return series.min(by: { abs($0.timestamp.timeIntervalSince(date)) < abs($1.timestamp.timeIntervalSince(date)) })
            }
            return series.last ?? model.snapshots.last
        }()

        let upRate = activeSnap?.uploadBytesPerSec ?? 0
        let downRate = activeSnap?.downloadBytesPerSec ?? 0
        let peakRate = series.map { max($0.uploadBytesPerSec, $0.downloadBytesPerSec) }.max() ?? 0
        let yMax = max(1024.0, peakRate * 1.2)

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "network")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.rxAccent)
                        .frame(width: 20, height: 20)
                        .background(Color.rxAccent.opacity(0.12), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    CapsLabel("Live Network")
                }

                Spacer(minLength: 6)

                if pinnedNetworkSnapshotID != nil {
                    Button {
                        withAnimation(.snappy(duration: 0.18)) { pinnedNetworkSnapshotID = nil }
                    } label: {
                        Label(String(localized: "Unpin"), systemImage: "pin.slash")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(Color.accentColor)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3.5)
                            .background(Color.accentColor.opacity(0.12), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }

                Menu {
                    ForEach(HomeFleetOverviewModel.TimeWindow.allCases) { window in
                        Button {
                            withAnimation(.easeInOut(duration: 0.2)) { timeWindow = window }
                        } label: {
                            Label(window.title, systemImage: timeWindow == window ? "checkmark" : "clock")
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(timeWindow.title)
                            .font(.caption2.weight(.medium))
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 8.5, weight: .semibold))
                    }
                    .foregroundStyle(.rxInkSecondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.rxSurfaceSunken, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(Color.rxHairline, lineWidth: 0.5)
                    )
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }

            HStack(spacing: 22) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Circle().fill(Color.rxSeries2).frame(width: 6, height: 6)
                        Text(String(localized: "Upload"))
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.rxInkSecondary)
                    }
                    Text("\(ShortBytes.string(upRate))/s")
                        .font(.system(size: 19, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.rxInk)
                        .contentTransition(.numericText())
                }

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Circle().fill(Color.rxAccent).frame(width: 6, height: 6)
                        Text(String(localized: "Download"))
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.rxInkSecondary)
                    }
                    Text("\(ShortBytes.string(downRate))/s")
                        .font(.system(size: 19, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.rxInk)
                        .contentTransition(.numericText())
                }

                Spacer(minLength: 4)

                Text(String(localized: "Peak \(ShortBytes.string(peakRate))/s"))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.rxInkTertiary)
            }

            if series.count < 2 {
                VStack(spacing: 8) {
                    RXLivePulseDot(color: .rxSeries2, size: 7, isActive: false)
                    Text(String(localized: "Collecting aggregated fleet network samples…"))
                        .font(.caption)
                        .foregroundStyle(.rxInkSecondary)
                }
                .frame(maxWidth: .infinity)
                .frame(height: 184)
            } else {
                Chart {
                    ForEach(series) { point in
                        AreaMark(
                            x: .value("Time", point.timestamp),
                            yStart: .value("Base", 0),
                            yEnd: .value("Upload", point.uploadBytesPerSec),
                            series: .value("Series", "upload")
                        )
                        .interpolationMethod(.monotone)
                        .foregroundStyle(
                            LinearGradient(
                                colors: [Color.rxSeries2.opacity(0.20), Color.rxSeries2.opacity(0.01)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )

                        LineMark(
                            x: .value("Time", point.timestamp),
                            y: .value("Upload", point.uploadBytesPerSec),
                            series: .value("Series", "upload")
                        )
                        .interpolationMethod(.monotone)
                        .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                        .foregroundStyle(Color.rxSeries2)

                        AreaMark(
                            x: .value("Time", point.timestamp),
                            yStart: .value("Base", 0),
                            yEnd: .value("Download", point.downloadBytesPerSec),
                            series: .value("Series", "download")
                        )
                        .interpolationMethod(.monotone)
                        .foregroundStyle(
                            LinearGradient(
                                colors: [Color.rxAccent.opacity(0.18), Color.rxAccent.opacity(0.01)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )

                        LineMark(
                            x: .value("Time", point.timestamp),
                            y: .value("Download", point.downloadBytesPerSec),
                            series: .value("Series", "download")
                        )
                        .interpolationMethod(.monotone)
                        .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                        .foregroundStyle(Color.rxAccent)
                    }

                    if let target = activeSnap, hoveredNetworkDate != nil || pinnedNetworkSnapshotID != nil {
                        RuleMark(x: .value("Selected", target.timestamp))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                            .foregroundStyle(Color.secondary.opacity(0.55))
                    }
                }
                .chartYScale(domain: 0 ... yMax)
                .chartYAxis {
                    AxisMarks(position: .leading, values: [0, yMax * 0.5, yMax]) { value in
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [3, 4]))
                            .foregroundStyle(Color.rxHairline.opacity(0.5))
                        AxisValueLabel {
                            if let rate = value.as(Double.self) {
                                Text("\(ShortBytes.string(rate))/s")
                                    .font(.system(size: 10).monospacedDigit())
                                    .foregroundStyle(.rxInkTertiary)
                            }
                        }
                    }
                }
                .chartXAxis(.hidden)
                .chartLegend(.hidden)
                .chartXSelection(value: $hoveredNetworkDate)
                .frame(height: 184)
                .contentShape(Rectangle())
                .onTapGesture {
                    if let snap = activeSnap {
                        withAnimation(.snappy(duration: 0.18)) {
                            pinnedNetworkSnapshotID = (pinnedNetworkSnapshotID == snap.id) ? nil : snap.id
                        }
                    }
                }
            }

            if let snap = activeSnap, hoveredNetworkDate != nil || pinnedNetworkSnapshotID != nil, !snap.topNodes.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        Text(snap.timestamp.formatted(date: .omitted, time: .standard))
                            .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                            .foregroundStyle(Color.accentColor)
                        ForEach(snap.topNodes.prefix(3)) { node in
                            Text("\(node.name) ↑\(ShortBytes.string(node.upload)) ↓\(ShortBytes.string(node.download))")
                                .font(.system(size: 10).monospacedDigit())
                                .foregroundStyle(.rxInkSecondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2.5)
                                .background(Color.rxSurfaceSunken, in: Capsule())
                        }
                    }
                }
            } else {
                HStack {
                    if let first = series.first?.timestamp {
                        Text(first.formatted(date: .omitted, time: .standard))
                            .font(.system(size: 10).monospacedDigit())
                            .foregroundStyle(.rxInkTertiary)
                    }
                    Spacer()
                    Text(String(localized: "Hover to inspect · Click chart to pin"))
                        .font(.system(size: 10))
                        .foregroundStyle(.rxInkTertiary)
                    Spacer()
                    if let last = series.last?.timestamp {
                        Text(last.formatted(date: .omitted, time: .standard))
                            .font(.system(size: 10).monospacedDigit())
                            .foregroundStyle(.rxInkTertiary)
                    }
                }
            }
        }
        .frame(minHeight: 332, alignment: .topLeading)
        .rxCard()
        .rxRise(5)
    }
}

private struct MacHeartbeatCaption: View {
    let lastHeartbeatAt: Date?
    let sampledAt: Date?

    var body: some View {
        Text(caption)
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.rxInkSecondary)
    }

    private var caption: String {
        guard let lastHeartbeatAt, let sampledAt else { return String(localized: "Waiting for telemetry…") }
        let seconds = max(0, Int(sampledAt.timeIntervalSince(lastHeartbeatAt)))
        return seconds <= 1
            ? String(localized: "Updated just now")
            : String(localized: "Updated \(seconds)s ago")
    }
}
