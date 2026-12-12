//
//  MobileHomeOverviewDashboard.swift
//  TamioMobile
//
//  Apple HIG adaptive Fleet Overview Dashboard for iPhone & iPad:
//  - 4 compact KPI summary tiles (2x2 on iPhone, 4-up on wide iPad)
//  - Switchable 4K NASA 3D Globe / 360° Interactive Flat Map card with
//    clickable region pills
//  - Aggregated Live Network Swift Charts card with touch scrub & tap-to-pin
//

import Charts
import MachineStatus
import MachineStatusView
import SwiftUI
import TamioDesign
import TamioModule

/// Shared `HomeFleetOverviewModel` lives in `MachineStatusView`.
typealias MobileFleetOverviewModel = HomeFleetOverviewModel

// MARK: - Adaptive iOS / iPadOS Fleet Overview Dashboard

struct MobileHomeOverviewDashboard: View {
    static let enabledKey = "sb.moe.tamio.homeOverviewDashboardEnabled"

    let machines: [RDMachine]
    let fleetSize: Int
    let sessions: [MonitorSession]
    let isWide: Bool

    @StateObject private var model = MobileFleetOverviewModel()
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.isHomeTabActive) private var isHomeTabActive
    @State private var inViewport = true

    private var latest: MobileFleetOverviewModel.Snapshot? { model.snapshots.last }
    private var isVisible: Bool { inViewport && isHomeTabActive && scenePhase == .active }
    private var isLargeFleet: Bool { fleetSize > 20 }

    var body: some View {
        if #available(iOS 18.0, *) {
            dashboard.onScrollVisibilityChange(threshold: 0.05) { inViewport = $0 }
        } else {
            dashboard.onGeometryChange(for: Bool.self) { proxy in
                guard let viewport = proxy.bounds(of: .scrollView) else { return true }
                return viewport.intersects(CGRect(origin: .zero, size: proxy.size))
            } action: { inViewport = $0 }
        }
    }

    private var dashboard: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Row 1: 4 Adaptive KPI Cards (4-across on wide iPad, 2x2 on iPhone)
            if isWide {
                HStack(spacing: 10) {
                    onlineNodesCard
                    avgCPUCard
                    memoryUsageCard
                    regionsCard
                }
            } else {
                LazyVGrid(
                    columns: [
                        GridItem(.flexible(), spacing: 10),
                        GridItem(.flexible(), spacing: 10),
                    ],
                    spacing: 10
                ) {
                    onlineNodesCard
                    avgCPUCard
                    memoryUsageCard
                    regionsCard
                }
            }

            // Row 2: Isolated child cards so chart scrubbing / globe selection never invalidate the KPI row
            if isWide {
                HStack(alignment: .top, spacing: 10) {
                    MobileNodeDistributionCard(
                        regions: model.regions,
                        isWide: isWide,
                        isVisible: isVisible,
                        isLargeFleet: isLargeFleet
                    )
                    .equatable()
                    .frame(maxWidth: .infinity)
                    MobileLiveNetworkCard(model: model, isWide: isWide)
                        .frame(maxWidth: .infinity)
                }
            } else {
                VStack(spacing: 10) {
                    MobileNodeDistributionCard(
                        regions: model.regions,
                        isWide: isWide,
                        isVisible: isVisible,
                        isLargeFleet: isLargeFleet
                    )
                    .equatable()
                    MobileLiveNetworkCard(model: model, isWide: isWide)
                }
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

    // MARK: - Card Container Helper

    private func mobileCard(minHeight: CGFloat = 104, @ViewBuilder content: () -> some View) -> some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        return content()
            .padding(13)
            .frame(maxWidth: .infinity, minHeight: minHeight, alignment: .topLeading)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: shape)
            .overlay(
                shape.strokeBorder(
                    Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.07),
                    lineWidth: 0.5
                )
            )
    }

    // MARK: - KPI 1: Online Nodes

    private var onlineNodesCard: some View {
        let total = machines.count
        let online = min(total, latest?.onlineCount ?? 0)
        let allOnline = total > 0 && online == total
        let statusTint: Color = allOnline ? .rxSuccess : (online > 0 ? .rxWarning : .rxDanger)
        let ratio = total > 0 ? Double(online) / Double(total) : 0

        return mobileCard {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 5) {
                    Text(String(localized: "Online Nodes"))
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 2)
                    RXLivePulseDot(color: statusTint, size: 6, isActive: false)
                }

                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text("\(online)")
                        .font(.title2.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.primary)
                        .contentTransition(.numericText())
                    Text("/ \(total)")
                        .font(.subheadline.weight(.medium).monospacedDigit())
                        .foregroundStyle(.tertiary)
                }
                .padding(.top, 4)

                Spacer(minLength: 6)

                MobileHeartbeatCaption(lastHeartbeatAt: model.lastHeartbeatAt, sampledAt: latest?.timestamp)
                    .padding(.bottom, 5)

                UsageBar(fraction: ratio, color: statusTint, height: 5)
            }
        }
    }

    // MARK: - KPI 2: Fleet CPU

    private var avgCPUCard: some View {
        let cpu = latest?.avgCPU ?? 0
        let cores = latest?.totalCores ?? 0
        let series = model.snapshots.suffix(24).map(\.avgCPU)
        let tint = rxUsageColor(cpu, base: .rxAccent)

        return mobileCard {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 4) {
                    Text(String(localized: "Average CPU"))
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 2)
                    if cores > 0 {
                        Text(String(localized: "\(cores)c"))
                            .font(.system(size: 10, weight: .medium).monospacedDigit())
                            .foregroundStyle(.tertiary)
                    }
                }

                HStack(alignment: .firstTextBaseline, spacing: 2) {
                    Text(RXFormat.oneDecimal(cpu))
                        .font(.title2.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.primary)
                        .contentTransition(.numericText())
                    Text("%")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                }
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
                .frame(height: 22)
            }
        }
    }

    // MARK: - KPI 3: Fleet Memory

    private var memoryUsageCard: some View {
        let memPct = latest?.memoryPercent ?? 0
        let usedStr = ShortBytes.string(latest?.memoryUsedBytes ?? 0)
        let totalStr = ShortBytes.string(latest?.memoryTotalBytes ?? 0)
        let series = model.snapshots.suffix(24).map(\.memoryPercent)
        let tint = rxUsageColor(memPct, base: .rxSeries2)

        return mobileCard {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 4) {
                    Text(String(localized: "Memory Usage"))
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 2)
                }

                HStack(alignment: .firstTextBaseline, spacing: 2) {
                    Text(RXFormat.oneDecimal(memPct))
                        .font(.title2.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.primary)
                        .contentTransition(.numericText())
                    Text("%")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                .padding(.top, 4)

                if (latest?.memoryTotalBytes ?? 0) > 0 {
                    Text("\(usedStr) / \(totalStr)")
                        .font(.system(size: 10).monospacedDigit())
                        .foregroundStyle(.tertiary)
                        .padding(.top, 1)
                }

                Spacer(minLength: 4)

                Sparkline(
                    series,
                    maxValue: 100,
                    color: tint,
                    smooth: true,
                    showsLiveDot: true,
                    showsBaseline: true
                )
                .frame(height: 20)
            }
        }
    }

    // MARK: - KPI 4: Regions

    private var regionsCard: some View {
        let regionCount = model.regions.count
        let onlineRegions = model.regions.filter(\.hasOnline).count

        return mobileCard {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 4) {
                    Text(String(localized: "Regions"))
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 2)
                    Text("\(onlineRegions)/\(regionCount)")
                        .font(.system(size: 10, weight: .medium).monospacedDigit())
                        .foregroundStyle(.tertiary)
                }

                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text("\(regionCount)")
                        .font(.title2.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.primary)
                        .contentTransition(.numericText())
                    Text(regionCount == 1 ? String(localized: "region") : String(localized: "regions"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.top, 4)

                Spacer(minLength: 6)

                if !model.regions.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 5) {
                            ForEach(model.regions) { region in
                                HStack(spacing: 2.5) {
                                    Text(region.flag)
                                        .font(.caption2)
                                    Text(region.code)
                                        .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                                        .foregroundStyle(region.hasOnline ? Color.primary : Color.secondary)
                                }
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2.5)
                                .background(Color(uiColor: .tertiarySystemGroupedBackground), in: Capsule())
                            }
                        }
                    }
                } else {
                    Text(String(localized: "No region labels"))
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
        }
    }
}

private func mobileOverviewCard(
    colorScheme: ColorScheme,
    minHeight: CGFloat = 104,
    @ViewBuilder content: () -> some View
) -> some View {
    let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
    return content()
        .padding(13)
        .frame(maxWidth: .infinity, minHeight: minHeight, alignment: .topLeading)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: shape)
        .overlay(
            shape.strokeBorder(
                Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.07),
                lineWidth: 0.5
            )
        )
}

// MARK: - Isolated Node Distribution Card (3D Globe / Flat Map)

private struct MobileNodeDistributionCard: View, Equatable {
    let regions: [FleetRegionSummary]
    let isWide: Bool
    let isVisible: Bool
    let isLargeFleet: Bool

    nonisolated static func == (lhs: MobileNodeDistributionCard, rhs: MobileNodeDistributionCard) -> Bool {
        lhs.regions == rhs.regions
            && lhs.isWide == rhs.isWide
            && lhs.isVisible == rhs.isVisible
            && lhs.isLargeFleet == rhs.isLargeFleet
    }

    @AppStorage(HomeGlobeStyle.storageKey) private var globeStyleRaw: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @State private var selectedRegionCode: String?
    @State private var globeResetToken = 0

    private var globeStyle: HomeGlobeStyle {
        globeStyleRaw.flatMap(HomeGlobeStyle.init(rawValue:)) ?? (isLargeFleet ? .map : .globe)
    }

    var body: some View {
        mobileOverviewCard(colorScheme: colorScheme, minHeight: isWide ? 330 : 300) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    HStack(spacing: 6) {
                        Image(systemName: globeStyle == .globe ? "globe.asia.australia.fill" : "map.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.rxSeries2)
                            .frame(width: 22, height: 22)
                            .background(Color.rxSeries2.opacity(0.14), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        Text(String(localized: "Node Distribution"))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                    }

                    Spacer(minLength: 4)

                    if selectedRegionCode != nil {
                        Button {
                            HapticsPreference.impact()
                            withAnimation(reduceMotion ? nil : .snappy(duration: 0.22)) {
                                selectedRegionCode = nil
                                globeResetToken += 1
                            }
                        } label: {
                            Image(systemName: "arrow.counterclockwise")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .frame(width: 26, height: 26)
                                .background(Color(uiColor: .tertiarySystemGroupedBackground), in: Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Reset Globe View")
                    }

                    globeStyleSwitcher
                }

                MobileHomeGlobeMapView(
                    regions: regions,
                    style: globeStyle,
                    selectedRegionCode: selectedRegionCode,
                    resetToken: globeResetToken,
                    isVisible: isVisible
                ) { code in
                    withAnimation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.85)) {
                        selectedRegionCode = (selectedRegionCode == code) ? nil : code
                    }
                }
                .equatable()
                .frame(height: isWide ? 242 : 226)

                if !regions.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(regions) { region in
                                let selected = region.code == selectedRegionCode
                                Button {
                                    HapticsPreference.impact()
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
                                            .foregroundStyle(selected ? .primary : .secondary)
                                        Text("\(region.onlineCount)/\(region.totalCount)")
                                            .font(.caption2.monospacedDigit())
                                            .foregroundStyle(.tertiary)
                                    }
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 5)
                                    .background(
                                        selected
                                            ? Color.rxSeries2.opacity(colorScheme == .dark ? 0.20 : 0.13)
                                            : Color(uiColor: .tertiarySystemGroupedBackground),
                                        in: Capsule()
                                    )
                                    .overlay(
                                        Capsule().strokeBorder(
                                            selected ? Color.rxSeries2.opacity(0.55) : Color.primary.opacity(0.08),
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
                        .foregroundStyle(.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var globeStyleSwitcher: some View {
        HStack(spacing: 2) {
            ForEach(HomeGlobeStyle.allCases) { option in
                let active = option == globeStyle
                Button {
                    HapticsPreference.impact()
                    withAnimation(reduceMotion ? nil : .snappy(duration: 0.22)) {
                        globeStyleRaw = option.rawValue
                    }
                } label: {
                    Text(option.title)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(active ? .white : .secondary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(
                            active ? Color.accentColor : Color.clear,
                            in: Capsule()
                        )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .background(Color(uiColor: .tertiarySystemGroupedBackground), in: Capsule())
    }
}

// MARK: - Isolated Live Network Chart Card

private struct MobileLiveNetworkCard: View {
    @ObservedObject var model: MobileFleetOverviewModel
    let isWide: Bool

    @Environment(\.colorScheme) private var colorScheme
    @State private var timeWindow: MobileFleetOverviewModel.TimeWindow = .seconds60
    @State private var selectedNetworkDate: Date?
    @State private var pinnedNetworkSnapshotID: Int?

    var body: some View {
        let series = model.snapshots(in: timeWindow)
        let activeSnap: MobileFleetOverviewModel.Snapshot? = {
            if let pinnedID = pinnedNetworkSnapshotID, let hit = series.first(where: { $0.id == pinnedID }) {
                return hit
            }
            if let date = selectedNetworkDate {
                return series.min(by: { abs($0.timestamp.timeIntervalSince(date)) < abs($1.timestamp.timeIntervalSince(date)) })
            }
            return series.last ?? model.snapshots.last
        }()

        let upRate = activeSnap?.uploadBytesPerSec ?? 0
        let downRate = activeSnap?.downloadBytesPerSec ?? 0
        let peakRate = series.map { max($0.uploadBytesPerSec, $0.downloadBytesPerSec) }.max() ?? 0
        let yMax = max(1024.0, peakRate * 1.2)

        return mobileOverviewCard(colorScheme: colorScheme, minHeight: isWide ? 330 : 270) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    HStack(spacing: 6) {
                        Image(systemName: "network")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.rxAccent)
                            .frame(width: 22, height: 22)
                            .background(Color.rxAccent.opacity(0.14), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        Text(String(localized: "Live Network"))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                    }

                    Spacer(minLength: 4)

                    if pinnedNetworkSnapshotID != nil {
                        Button {
                            withAnimation(.snappy(duration: 0.18)) { pinnedNetworkSnapshotID = nil }
                        } label: {
                            Label(String(localized: "Unpin"), systemImage: "pin.slash")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(Color.accentColor)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(Color.accentColor.opacity(0.12), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }

                    Menu {
                        ForEach(MobileFleetOverviewModel.TimeWindow.allCases) { window in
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
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                }

                HStack(spacing: 18) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 5) {
                            Circle().fill(Color.rxSeries2).frame(width: 6, height: 6)
                            Text(String(localized: "Upload"))
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.secondary)
                        }
                        Text("\(ShortBytes.string(upRate))/s")
                            .font(.callout.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.primary)
                            .contentTransition(.numericText())
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 5) {
                            Circle().fill(Color.rxAccent).frame(width: 6, height: 6)
                            Text(String(localized: "Download"))
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.secondary)
                        }
                        Text("\(ShortBytes.string(downRate))/s")
                            .font(.callout.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.primary)
                            .contentTransition(.numericText())
                    }

                    Spacer(minLength: 4)

                    Text(String(localized: "Peak \(ShortBytes.string(peakRate))/s"))
                        .font(.system(size: 10).monospacedDigit())
                        .foregroundStyle(.tertiary)
                }

                if series.count < 2 {
                    VStack(spacing: 8) {
                        RXLivePulseDot(color: .rxSeries2, size: 7, isActive: false)
                        Text(String(localized: "Collecting aggregated fleet network samples…"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: isWide ? 184 : 152)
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

                        if let target = activeSnap, selectedNetworkDate != nil || pinnedNetworkSnapshotID != nil {
                            RuleMark(x: .value("Selected", target.timestamp))
                                .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                                .foregroundStyle(Color.secondary.opacity(0.55))
                        }
                    }
                    .chartYScale(domain: 0 ... yMax)
                    .chartYAxis {
                        AxisMarks(position: .leading, values: [0, yMax * 0.5, yMax]) { value in
                            AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [3, 4]))
                                .foregroundStyle(Color.primary.opacity(0.10))
                            AxisValueLabel {
                                if let rate = value.as(Double.self) {
                                    Text("\(ShortBytes.string(rate))/s")
                                        .font(.system(size: 10).monospacedDigit())
                                        .foregroundStyle(.tertiary)
                                }
                            }
                        }
                    }
                    .chartXAxis(.hidden)
                    .chartLegend(.hidden)
                    .chartXSelection(value: $selectedNetworkDate)
                    .frame(height: isWide ? 184 : 152)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        if let snap = activeSnap {
                            HapticsPreference.impact()
                            withAnimation(.snappy(duration: 0.18)) {
                                pinnedNetworkSnapshotID = (pinnedNetworkSnapshotID == snap.id) ? nil : snap.id
                            }
                        }
                    }
                }

                if let snap = activeSnap, selectedNetworkDate != nil || pinnedNetworkSnapshotID != nil, !snap.topNodes.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            Text(snap.timestamp.formatted(date: .omitted, time: .standard))
                                .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                                .foregroundStyle(Color.accentColor)
                            ForEach(snap.topNodes.prefix(3)) { node in
                                Text("\(node.name) ↑\(ShortBytes.string(node.upload)) ↓\(ShortBytes.string(node.download))")
                                    .font(.system(size: 10).monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3)
                                    .background(Color(uiColor: .tertiarySystemGroupedBackground), in: Capsule())
                            }
                        }
                    }
                } else {
                    HStack {
                        if let first = series.first?.timestamp {
                            Text(first.formatted(date: .omitted, time: .standard))
                                .font(.system(size: 10).monospacedDigit())
                                .foregroundStyle(.tertiary)
                        }
                        Spacer()
                        if let last = series.last?.timestamp {
                            Text(last.formatted(date: .omitted, time: .standard))
                                .font(.system(size: 10).monospacedDigit())
                                .foregroundStyle(.tertiary)
                        }
                    }
                }
            }
        }
    }
}

private struct MobileHeartbeatCaption: View {
    let lastHeartbeatAt: Date?
    let sampledAt: Date?

    var body: some View {
        Text(caption)
            .font(.system(size: 10).monospacedDigit())
            .foregroundStyle(.secondary)
    }

    private var caption: String {
        guard let lastHeartbeatAt, let sampledAt else { return String(localized: "Waiting…") }
        let secs = max(0, Int(sampledAt.timeIntervalSince(lastHeartbeatAt)))
        return secs <= 1
            ? String(localized: "Updated just now")
            : String(localized: "Updated \(secs)s ago")
    }
}
