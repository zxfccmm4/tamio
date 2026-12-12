//
//  HomeView.swift
//  TamioMobile
//
//  Apple-native server telemetry cards on a grouped canvas:
//  - Header: live status dot, optional country flag, server title, concise
//    OS + uptime subtitle (or host when offline), and a crisp quick-terminal
//    icon button.
//  - Telemetry body: three symmetrical circular gauges (CPU, Memory/Swap,
//    Disk) with compact capacity sublabels so every Linux and macOS host
//    shares identical visual balance.
//  - Footer strip: live network ↑/↓ throughput (tap to flip to cumulative
//    totals) alongside system load averages.
//

import Combine
import MachineStatus
import MachineStatusView
import SwiftUI
import TamioDesign
import TamioModule

private enum MobileHomeCardStyle: String, CaseIterable, Identifiable {
    case standard
    case telemetry
    case compact
    case list

    static let storageKey = "sb.moe.tamio.homeCardStyle"

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .standard: "Standard"
        case .telemetry: "Telemetry"
        case .compact: "Compact"
        case .list: "List"
        }
    }

    var systemImage: String {
        switch self {
        case .standard: "rectangle.grid.2x2"
        case .telemetry: "waveform.path.ecg.rectangle"
        case .compact: "square.grid.3x2"
        case .list: "list.bullet.below.rectangle"
        }
    }
}

struct HomeView: View {
    @EnvironmentObject var store: TamioStore
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.isHomeTabActive) private var isHomeTabActive
    @Environment(\.serverActions) private var actions
    @ObservedObject private var live = LiveStatusCenter.shared
    @ObservedObject private var displayStore = HomeDisplayStore.shared
    @StateObject private var orderWatcher = HomeLiveOrderWatcher()

    private var isHomeActive: Bool { isHomeTabActive && scenePhase == .active }

    @AppStorage(MobileHomeCardStyle.storageKey) private var cardStyleRaw = MobileHomeCardStyle.standard.rawValue
    @AppStorage(MobileHomeOverviewDashboard.enabledKey) private var showOverviewDashboard = true

    @State private var search = ""
    @State private var groupFilter: String?
    @State private var selectedMachine: RDMachine.ID?
    @State private var pageWidth: CGFloat = 0
    @State private var showReorderSheet = false
    @State private var draggingMachineID: RDMachine.ID?
    @State private var dropTargetMachineID: RDMachine.ID?
    @Namespace private var zoomNamespace
    @Namespace private var stylePickerNamespace

    private var cardStyle: MobileHomeCardStyle {
        MobileHomeCardStyle(rawValue: cardStyleRaw) ?? .standard
    }

    private var sideBySide: Bool { sizeClass == .regular && pageWidth >= 800 }
    private var isWideDashboard: Bool {
        let effectiveWidth = sideBySide && selectedMachine != nil ? max(0, pageWidth - 420) : pageWidth
        return sizeClass == .regular && effectiveWidth >= 760
    }

    private var groups: [String] {
        Set(store.machineGroup.machines.map(\.group))
            .filter { !$0.isEmpty }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    private var groupFilteredMachines: [RDMachine] {
        store.machineGroup.machines.filter { machine in
            if let groupFilter, machine.group != groupFilter { return false }
            if !search.isEmpty { return machine.isQualifiedForSearch(text: search) }
            return true
        }
    }

    private func arrange(_ machines: [RDMachine]) -> (visible: [RDMachine], hiddenOfflineCount: Int) {
        _ = orderWatcher.revision
        return displayStore.arrange(
            machines,
            sessionLookup: { live.session(for: $0) },
            liveEnabled: live.isEnabled
        )
    }

    private func syncOrderWatcher() {
        let sessions = groupFilteredMachines.compactMap { live.session(for: $0.id) }
        let needsPhase = (displayStore.hideOffline && live.isEnabled) || displayStore.sortOrder.tracksSessionPhase
        let needsMetrics = live.isEnabled && displayStore.sortOrder.tracksLiveMetrics
        orderWatcher.bind(sessions: sessions, needsPhase: needsPhase, needsMetrics: needsMetrics, active: isHomeActive)
    }

    private var gridColumns: [GridItem] {
        switch cardStyle {
        case .standard, .telemetry:
            if sizeClass == .compact {
                return [GridItem(.flexible(), spacing: 10)]
            }
            return [GridItem(.adaptive(minimum: 310, maximum: 440), spacing: 12)]
        case .compact:
            if sizeClass == .compact {
                return [
                    GridItem(.flexible(), spacing: 10),
                    GridItem(.flexible(), spacing: 10),
                ]
            }
            return [GridItem(.adaptive(minimum: 205, maximum: 285), spacing: 10)]
        case .list:
            return [GridItem(.flexible(), spacing: 0)]
        }
    }

    var body: some View {
        let allMachines = store.machineGroup.machines
        let currentGroups = groups
        let groupMachines = groupFilteredMachines
        let arrangedResult = arrange(groupMachines)

        HStack(spacing: 0) {
            cardsCanvas(
                allMachines: allMachines,
                currentGroups: currentGroups,
                groupMachines: groupMachines,
                arranged: arrangedResult
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if sideBySide, let selectedMachine, store.machineGroup[selectedMachine].isNotPlaceholder() {
                Divider()
                NavigationStack {
                    ServerDetailView(machineID: selectedMachine, embedded: true)
                }
                .id(selectedMachine)
                .frame(width: 420)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { pageWidth = $0 }
        .appleGroupedBackground()
        .navigationTitle("Home")
        .navigationBarTitleDisplayMode(.large)
        .searchable(text: $search, prompt: Text("Search servers"))
        .navigationDestination(item: Binding(
            get: { sideBySide ? nil : selectedMachine.map(SelectedMachine.init) },
            set: { selectedMachine = $0?.id }
        )) { item in
            ServerDetailView(machineID: item.id)
                .appleZoomDestination(sourceID: item.id, in: zoomNamespace)
        }
        .onAppear { syncOrderWatcher() }
        .onChange(of: currentGroups) { _, next in
            if let groupFilter, !next.contains(groupFilter) { self.groupFilter = nil }
        }
        .onChange(of: allMachines.map(\.id)) { _, ids in
            if let selectedMachine, !ids.contains(selectedMachine) {
                self.selectedMachine = nil
            }
            syncOrderWatcher()
        }
        .onChange(of: Set(live.sessions.keys)) { _, _ in syncOrderWatcher() }
        .onChange(of: live.isEnabled) { _, _ in syncOrderWatcher() }
        .onChange(of: displayStore.hideOffline) { _, _ in syncOrderWatcher() }
        .onChange(of: displayStore.sortOrder) { _, _ in syncOrderWatcher() }
        .onChange(of: groupFilter) { _, _ in syncOrderWatcher() }
        .onChange(of: search) { _, _ in syncOrderWatcher() }
        .onChange(of: isHomeActive) { _, _ in syncOrderWatcher() }
        .sheet(isPresented: $showReorderSheet) {
            MobileHomeReorderSheet(
                visibleMachines: arrangedResult.visible,
                allMachines: allMachines,
                redacted: store.machineRedacted
            )
        }
        .task {
            await MachineGeoLocator.shared.backfillMissingRegions(in: store)
        }
        #if DEBUG
        .onAppear {
            if ProcessInfo.processInfo.environment["TAMIO_PREVIEW_OPEN"] == "inspector" {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                    selectedMachine = store.machineGroup.machines.first?.id
                }
            }
        }
        #endif
    }

    @ViewBuilder
    private func cardsCanvas(
        allMachines: [RDMachine],
        currentGroups: [String],
        groupMachines: [RDMachine],
        arranged: (visible: [RDMachine], hiddenOfflineCount: Int)
    ) -> some View {
        if allMachines.isEmpty {
            ContentUnavailableView {
                Label("No Servers Yet", systemImage: "server.rack")
            } description: {
                Text("Add your first SSH server to monitor live metrics, browse SFTP files, and open Ghostty terminals.")
            } actions: {
                Button("New Server") {
                    actions.newServer()
                }
                .appleProminentButton()
            }
        } else {
            if groupMachines.isEmpty {
                ContentUnavailableView.search(text: search)
            } else {
                let machines = arranged.visible
                let hiddenOfflineCount = arranged.hiddenOfflineCount
                let dashboardSessions = groupMachines.compactMap { live.session(for: $0.id) }
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if !currentGroups.isEmpty {
                            MobileGroupFilterBar(groups: currentGroups, selection: $groupFilter)
                        }

                        if showOverviewDashboard {
                            MobileHomeOverviewDashboard(
                                machines: groupMachines,
                                fleetSize: allMachines.count,
                                sessions: dashboardSessions,
                                isWide: isWideDashboard
                            )
                            .padding(.horizontal, 14)
                            .transition(.opacity.combined(with: .move(edge: .top)))
                        }

                        homeControlsBar(
                            visibleMachines: machines,
                            groupMachines: groupMachines,
                            allMachines: allMachines,
                            sessions: dashboardSessions,
                            hiddenOfflineCount: hiddenOfflineCount
                        )
                        .padding(.horizontal, 16)

                        if machines.isEmpty, hiddenOfflineCount > 0 {
                            ContentUnavailableView {
                                Label(String(localized: "All Servers Offline"), systemImage: "eye.slash")
                            } description: {
                                Text(String(localized: "\(hiddenOfflineCount) offline servers are currently hidden."))
                            } actions: {
                                Button(String(localized: "Show Offline Servers")) {
                                    HapticsPreference.impact()
                                    withAnimation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.86)) {
                                        displayStore.hideOffline = false
                                    }
                                }
                                .appleProminentButton()
                            }
                            .padding(.vertical, 32)
                        } else {
                            Group {
                                if cardStyle == .list {
                                    MobileServerListTableCard(
                                        machines: machines,
                                        live: live,
                                        redacted: store.machineRedacted,
                                        selectedMachine: sideBySide ? selectedMachine : nil,
                                        isWide: sizeClass == .regular,
                                        isHomeActive: isHomeActive,
                                        zoomNamespace: zoomNamespace,
                                        onOpenDetail: { id in selectedMachine = id }
                                    )
                                } else {
                                    let allowsDragReorder = displayStore.sortOrder == .custom && machines.count <= 20
                                    LazyVGrid(columns: gridColumns, spacing: 10) {
                                        ForEach(machines) { machine in
                                            Group {
                                                switch cardStyle {
                                                case .standard:
                                                    ServerStatusCard(
                                                        machine: machine,
                                                        session: live.session(for: machine.id),
                                                        liveEnabled: live.isEnabled,
                                                        redacted: store.machineRedacted,
                                                        showServerNotes: store.showServerNotes,
                                                        showRenewalReminder: store.showRenewalReminder,
                                                        isSelected: sideBySide && selectedMachine == machine.id,
                                                        onOpenDetail: { selectedMachine = machine.id }
                                                    )
                                                    .appleZoomSource(id: machine.id, in: zoomNamespace, cornerRadius: 16)
                                                case .telemetry:
                                                    ServerTelemetryCard(
                                                        machine: machine,
                                                        session: live.session(for: machine.id),
                                                        liveEnabled: live.isEnabled,
                                                        redacted: store.machineRedacted,
                                                        isSelected: sideBySide && selectedMachine == machine.id,
                                                        onOpenDetail: { selectedMachine = machine.id }
                                                    )
                                                    .appleZoomSource(id: machine.id, in: zoomNamespace, cornerRadius: 16)
                                                case .compact:
                                                    ServerCompactCard(
                                                        machine: machine,
                                                        session: live.session(for: machine.id),
                                                        liveEnabled: live.isEnabled,
                                                        redacted: store.machineRedacted,
                                                        isSelected: sideBySide && selectedMachine == machine.id,
                                                        onOpenDetail: { selectedMachine = machine.id }
                                                    )
                                                    .appleZoomSource(id: machine.id, in: zoomNamespace, cornerRadius: 14)
                                                case .list:
                                                    EmptyView()
                                                }
                                            }
                                            .refreshVisibleServerStatus(machine.id, active: isHomeActive)
                                            .modifier(MobileCardDragModifier(
                                                enabled: allowsDragReorder,
                                                machine: machine,
                                                cornerRadius: cardStyle == .compact ? 14 : 16,
                                                redacted: store.machineRedacted,
                                                reduceMotion: reduceMotion,
                                                visibleMachines: machines,
                                                allMachines: allMachines,
                                                displayStore: displayStore,
                                                draggingMachineID: $draggingMachineID,
                                                dropTargetMachineID: $dropTargetMachineID
                                            ))
                                        }
                                    }
                                }
                            }
                            .padding(.horizontal, 14)
                            .animation(reduceMotion ? nil : .spring(response: 0.34, dampingFraction: 0.86), value: cardStyle)
                        }
                    }
                    .animation(reduceMotion ? nil : .spring(response: 0.36, dampingFraction: 0.86), value: showOverviewDashboard)
                    .padding(.top, 4)
                    .padding(.bottom, 28)
                }
            }
        }
    }

    @ViewBuilder
    private func homeControlsBar(
        visibleMachines: [RDMachine],
        groupMachines: [RDMachine],
        allMachines: [RDMachine],
        sessions: [MonitorSession],
        hiddenOfflineCount: Int
    ) -> some View {
        let onlineCount = sessions.filter { $0.phase == .connected && $0.status.hasData }.count

        if sizeClass == .regular {
            HStack(alignment: .center, spacing: 8) {
                overviewTitleCluster(
                    visibleCount: visibleMachines.count,
                    totalCount: groupMachines.count,
                    onlineCount: onlineCount,
                    sessions: sessions,
                    groupMachines: groupMachines
                )

                Spacer(minLength: 8)

                if live.isEnabled {
                    hideOfflineToggleButton(hiddenCount: hiddenOfflineCount, showsLabel: true)
                }
                sortOrderMenu(allMachines: allMachines, showsLabel: true)
                dashboardToggleButton(showsLabel: true)
                cardStyleSwitcher
            }
        } else {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center, spacing: 8) {
                    overviewTitleCluster(
                        visibleCount: visibleMachines.count,
                        totalCount: groupMachines.count,
                        onlineCount: onlineCount,
                        sessions: sessions,
                        groupMachines: groupMachines
                    )

                    Spacer(minLength: 6)

                    if live.isEnabled {
                        hideOfflineToggleButton(hiddenCount: hiddenOfflineCount, showsLabel: false)
                    }
                    dashboardToggleButton(showsLabel: false)
                }

                HStack(alignment: .center, spacing: 8) {
                    sortOrderMenu(allMachines: allMachines, showsLabel: true)
                    Spacer(minLength: 6)
                    cardStyleSwitcher
                }
            }
            .padding(.top, 2)
        }
    }

    @ViewBuilder
    private func overviewTitleCluster(
        visibleCount: Int,
        totalCount: Int,
        onlineCount: Int,
        sessions: [MonitorSession],
        groupMachines: [RDMachine]
    ) -> some View {
        if showOverviewDashboard {
            HStack(spacing: 8) {
                Text(String(localized: "Nodes Overview"))
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .fixedSize()

                HStack(spacing: 5) {
                    if live.isEnabled, totalCount > 0 {
                        Circle()
                            .fill(onlineCount > 0 ? Color.rxSuccess : Color.secondary.opacity(0.45))
                            .frame(width: 6, height: 6)
                        Text("\(onlineCount)/\(visibleCount)")
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.secondary)
                    } else {
                        Text("\(visibleCount)")
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color(uiColor: .secondarySystemGroupedBackground), in: Capsule())
                .overlay(
                    Capsule().strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.06), lineWidth: 0.5)
                )
            }
        } else if live.isEnabled, groupMachines.count > 1 {
            FleetStatusLine(machines: groupMachines, sessions: sessions, isActive: isHomeActive)
        } else {
            HStack(spacing: 8) {
                Text(String(localized: "Servers"))
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(.primary)
                Text("\(visibleCount)")
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color(uiColor: .secondarySystemGroupedBackground), in: Capsule())
            }
        }
    }

    private func hideOfflineToggleButton(hiddenCount: Int, showsLabel: Bool) -> some View {
        let active = displayStore.hideOffline
        return Button {
            HapticsPreference.impact()
            withAnimation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.86)) {
                displayStore.hideOffline.toggle()
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: active ? "eye.slash.fill" : "eye.slash")
                    .font(.system(size: 11.5, weight: .semibold))
                if showsLabel {
                    Text(String(localized: "Hide Offline"))
                        .font(.caption.weight(.medium))
                }
                if active, hiddenCount > 0 {
                    Text("\(hiddenCount)")
                        .font(.system(size: 10.5, weight: .bold).monospacedDigit())
                }
            }
            .foregroundStyle(active ? Color.accentColor : Color.secondary)
            .padding(.horizontal, showsLabel ? 10 : 9)
            .padding(.vertical, 6.5)
            .background(
                active
                    ? Color.accentColor.opacity(colorScheme == .dark ? 0.20 : 0.12)
                    : Color(uiColor: .secondarySystemGroupedBackground),
                in: Capsule()
            )
            .overlay(
                Capsule().strokeBorder(
                    active ? Color.accentColor.opacity(0.35) : Color.primary.opacity(0.08),
                    lineWidth: 0.6
                )
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(active
            ? String(localized: "Show offline servers")
            : String(localized: "Hide offline servers"))
    }

    private func sortOrderMenu(allMachines: [RDMachine], showsLabel: Bool) -> some View {
        let isCustom = displayStore.sortOrder == .custom
        return Menu {
            ForEach(HomeSortOrder.allCases) { order in
                Button {
                    HapticsPreference.impact()
                    withAnimation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.86)) {
                        displayStore.sortOrder = order
                    }
                } label: {
                    if displayStore.sortOrder == order {
                        Label(order.title, systemImage: "checkmark")
                    } else {
                        Label(order.title, systemImage: order.systemImage)
                    }
                }
            }
            Divider()
            Button {
                HapticsPreference.impact()
                showReorderSheet = true
            } label: {
                Label(String(localized: "Reorder Servers…"), systemImage: "line.3.horizontal")
            }
            if !displayStore.customOrder.isEmpty {
                Button {
                    HapticsPreference.impact()
                    withAnimation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.86)) {
                        displayStore.resetCustomOrder(allMachines: allMachines)
                        displayStore.sortOrder = .custom
                    }
                } label: {
                    Label(String(localized: "Reset Custom Order"), systemImage: "arrow.counterclockwise")
                }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "arrow.up.arrow.down")
                    .font(.system(size: 11, weight: .semibold))
                if showsLabel {
                    Text(displayStore.sortOrder.shortTitle)
                        .font(.caption.weight(.medium))
                }
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .bold))
                    .opacity(0.65)
            }
            .foregroundStyle(isCustom ? Color.secondary : Color.accentColor)
            .padding(.horizontal, 10)
            .padding(.vertical, 6.5)
            .background(
                isCustom
                    ? Color(uiColor: .secondarySystemGroupedBackground)
                    : Color.accentColor.opacity(colorScheme == .dark ? 0.20 : 0.12),
                in: Capsule()
            )
            .overlay(
                Capsule().strokeBorder(
                    isCustom ? Color.primary.opacity(0.08) : Color.accentColor.opacity(0.35),
                    lineWidth: 0.6
                )
            )
        }
        .accessibilityLabel(String(localized: "Sort Servers"))
    }

    private func dashboardToggleButton(showsLabel: Bool) -> some View {
        Button {
            HapticsPreference.impact()
            withAnimation(reduceMotion ? nil : .spring(response: 0.34, dampingFraction: 0.86)) {
                showOverviewDashboard.toggle()
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "globe.asia.australia.fill")
                    .font(.system(size: 11.5, weight: .semibold))
                if showsLabel {
                    Text(String(localized: "Dashboard"))
                        .font(.caption.weight(.medium))
                }
            }
            .foregroundStyle(showOverviewDashboard ? Color.accentColor : Color.secondary)
            .padding(.horizontal, showsLabel ? 10 : 9)
            .padding(.vertical, 6.5)
            .background(
                showOverviewDashboard
                    ? Color.accentColor.opacity(colorScheme == .dark ? 0.20 : 0.12)
                    : Color(uiColor: .secondarySystemGroupedBackground),
                in: Capsule()
            )
            .overlay(
                Capsule().strokeBorder(
                    showOverviewDashboard ? Color.accentColor.opacity(0.35) : Color.primary.opacity(0.08),
                    lineWidth: 0.6
                )
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(showOverviewDashboard
            ? String(localized: "Hide Fleet Overview Dashboard")
            : String(localized: "Show Fleet Overview Dashboard"))
    }

    private var cardStyleSwitcher: some View {
        HStack(spacing: 2) {
            ForEach(MobileHomeCardStyle.allCases) { style in
                let active = style == cardStyle
                Button {
                    HapticsPreference.impact()
                    withAnimation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.84)) {
                        cardStyleRaw = style.rawValue
                    }
                } label: {
                    HStack(spacing: 3.5) {
                        Image(systemName: style.systemImage)
                            .font(.system(size: 11, weight: .semibold))
                        if active, sizeClass == .regular {
                            Text(style.title)
                                .font(.caption2.weight(.semibold))
                                .transition(.opacity.combined(with: .scale(scale: 0.92)))
                        }
                    }
                    .foregroundStyle(active ? Color.accentColor : Color.secondary)
                    .padding(.horizontal, active && sizeClass == .regular ? 9 : 7)
                    .padding(.vertical, 5)
                    .background {
                        if active {
                            Capsule()
                                .fill(Color.accentColor.opacity(colorScheme == .dark ? 0.22 : 0.14))
                                .matchedGeometryEffect(id: "mobile-home-card-style-pill", in: stylePickerNamespace)
                        }
                    }
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(style.title)
            }
        }
        .padding(3)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: Capsule())
        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
    }

    private struct SelectedMachine: Identifiable, Hashable { let id: RDMachine.ID }
}

/// Attaches UIKit drag-and-drop interactions only when direct card reordering is active
/// (custom order on smaller fleets) so large or auto-sorted grids scroll without extra recognizers.
private struct MobileCardDragModifier: ViewModifier {
    let enabled: Bool
    let machine: RDMachine
    let cornerRadius: CGFloat
    let redacted: RDMachine.RedactedLevel
    let reduceMotion: Bool
    let visibleMachines: [RDMachine]
    let allMachines: [RDMachine]
    let displayStore: HomeDisplayStore
    @Binding var draggingMachineID: RDMachine.ID?
    @Binding var dropTargetMachineID: RDMachine.ID?

    func body(content: Content) -> some View {
        if enabled {
            let isDropTarget = dropTargetMachineID == machine.id && draggingMachineID != machine.id
            content
                .overlay {
                    if isDropTarget {
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                    }
                }
                .draggable(machine.id.uuidString) {
                    HStack(spacing: 6) {
                        if let flag = machine.countryFlag { Text(flag) }
                        Text(redacted == .all ? "••••••" : machine.name)
                            .font(.caption.weight(.semibold))
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color(uiColor: .secondarySystemGroupedBackground), in: Capsule())
                    .onAppear { draggingMachineID = machine.id }
                }
                .dropDestination(for: String.self) { items, _ in
                    defer {
                        draggingMachineID = nil
                        dropTargetMachineID = nil
                    }
                    guard let raw = items.first,
                          let sourceID = UUID(uuidString: raw),
                          sourceID != machine.id
                    else { return false }
                    HapticsPreference.impact()
                    withAnimation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.86)) {
                        displayStore.move(sourceID: sourceID, to: machine.id, visibleMachines: visibleMachines, allMachines: allMachines)
                    }
                    return true
                } isTargeted: { targeted in
                    if targeted {
                        dropTargetMachineID = machine.id
                    } else if dropTargetMachineID == machine.id {
                        dropTargetMachineID = nil
                    }
                }
        } else {
            content
        }
    }
}

/// A session keeps its reference identity while readings mutate in place.
/// Capturing `phase` and `lastUpdate` in a value snapshot lets SwiftUI diff
/// child card bodies cleanly from the parent's single subscription.
private struct MobileHomeCardReading: Equatable {
    private let session: MonitorSession
    let phase: MonitorSession.Phase
    let lastUpdate: Date?

    init(_ session: MonitorSession) {
        self.session = session
        phase = session.phase
        lastUpdate = session.lastUpdate
    }

    var status: ServerStatus { session.status }
    var cpuHistory: [Double] { session.history.cpu }
}

// MARK: - Subtle Fleet Summary Line

/// Compact single-line fleet pulse above multi-server grids without adding a heavy banner.
private struct FleetStatusLine: View {
    let machines: [RDMachine]
    let sessions: [MonitorSession]
    let isActive: Bool

    @StateObject private var watcher = Watcher()

    private var sessionIDs: [MonitorSession.ID] { sessions.map(\.id) }

    var body: some View {
        let _ = watcher.revision
        let online = sessions.filter { $0.phase == .connected && $0.status.hasData }.count
        let offline = sessions.filter {
            if case .failed = $0.phase { return true }
            return false
        }.count

        HStack(spacing: 8) {
            MobileStatusDot(state: online > 0 ? .online : (offline > 0 ? .offline : .connecting))
            Text("\(online) of \(machines.count) online")
                .font(.caption.weight(.medium).monospacedDigit())
                .foregroundStyle(.secondary)
            if offline > 0 {
                Text("·")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                Text("\(offline) offline")
                    .font(.caption.weight(.medium).monospacedDigit())
                    .foregroundStyle(.red)
            }
        }
        .onAppear { watcher.bind(sessions, active: isActive) }
        .onChange(of: sessionIDs) { _, _ in watcher.bind(sessions, active: isActive) }
        .onChange(of: isActive) { _, active in watcher.bind(sessions, active: active) }
    }

    @MainActor
    private final class Watcher: ObservableObject {
        @Published var revision = 0
        private var boundIDs: [MonitorSession.ID] = []
        private var boundActive = false
        private var cancellables = Set<AnyCancellable>()
        private let trigger = PassthroughSubject<Void, Never>()
        private var triggerCancellable: AnyCancellable?

        func bind(_ sessions: [MonitorSession], active: Bool) {
            let ids = sessions.map(\.id)
            guard ids != boundIDs || active != boundActive else { return }
            let resumed = active && !boundActive && !boundIDs.isEmpty
            boundIDs = ids
            boundActive = active
            cancellables.removeAll()
            triggerCancellable?.cancel()
            triggerCancellable = nil
            guard active, !sessions.isEmpty else { return }
            if resumed { revision &+= 1 }
            triggerCancellable = trigger
                .debounce(for: .milliseconds(250), scheduler: RunLoop.main)
                .sink { [weak self] in self?.revision &+= 1 }
            for session in sessions {
                session.$phase
                    .dropFirst()
                    .combineLatest(session.$lastUpdate.map { $0 != nil }.removeDuplicates())
                    .sink { [weak self] _, _ in self?.trigger.send(()) }
                    .store(in: &cancellables)
            }
        }
    }
}

// MARK: - Redesigned Apple-Native Server Card

private struct ServerStatusCard: View {
    let machine: RDMachine
    let session: MonitorSession?
    let liveEnabled: Bool
    let redacted: RDMachine.RedactedLevel
    let showServerNotes: Bool
    let showRenewalReminder: Bool
    let isSelected: Bool
    let onOpenDetail: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    private var cardShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: 16, style: .continuous)
    }

    var body: some View {
        Group {
            if let session {
                ObservedContent(
                    machine: machine,
                    session: session,
                    redacted: redacted,
                    showServerNotes: showServerNotes,
                    showRenewalReminder: showRenewalReminder
                )
            } else {
                StaticContent(
                    machine: machine,
                    liveEnabled: liveEnabled,
                    redacted: redacted,
                    showServerNotes: showServerNotes,
                    showRenewalReminder: showRenewalReminder
                )
            }
        }
        .frame(maxWidth: .infinity, minHeight: 148, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: cardShape)
        .overlay {
            if isSelected {
                cardShape.strokeBorder(Color.accentColor.opacity(0.65), lineWidth: 1.5)
            } else {
                cardShape.strokeBorder(
                    Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.07),
                    lineWidth: 0.5
                )
            }
        }
        .contentShape(cardShape)
        .onTapGesture(perform: onOpenDetail)
        .contextMenu {
            ServerMenuItems(machine: machine.id)
        }
        .accessibilityElement(children: .contain)
    }

    /// Single `MonitorSession` observer for the entire card (dot, OS logo, subtitle, and metrics)
    /// instead of 4 separate subscriptions firing on every telemetry tick.
    private struct ObservedContent: View {
        let machine: RDMachine
        @ObservedObject var session: MonitorSession
        let redacted: RDMachine.RedactedLevel
        let showServerNotes: Bool
        let showRenewalReminder: Bool

        var body: some View {
            let reading = MobileHomeCardReading(session)
            let dotState = CardHeaderHelper.dotState(for: reading)
            let isConnected = reading.phase == .connected && reading.status.hasData
            VStack(alignment: .leading, spacing: 0) {
                CardHeaderRow(
                    machine: machine,
                    dotState: dotState,
                    releaseName: isConnected ? reading.status.system.releaseName : nil,
                    uptimeSec: isConnected ? reading.status.system.uptimeSec : 0,
                    redacted: redacted,
                    showServerNotes: showServerNotes,
                    showRenewalReminder: showRenewalReminder
                )
                CardLiveBody(reading: reading, machine: machine)
            }
        }
    }

    private struct StaticContent: View {
        let machine: RDMachine
        let liveEnabled: Bool
        let redacted: RDMachine.RedactedLevel
        let showServerNotes: Bool
        let showRenewalReminder: Bool

        var body: some View {
            VStack(alignment: .leading, spacing: 0) {
                CardHeaderRow(
                    machine: machine,
                    dotState: .idle,
                    releaseName: nil,
                    uptimeSec: 0,
                    redacted: redacted,
                    showServerNotes: showServerNotes,
                    showRenewalReminder: showRenewalReminder
                )
                CardUnmonitoredBody(machine: machine, liveEnabled: liveEnabled)
            }
        }
    }
}

// MARK: - Header Helpers

private enum CardHeaderHelper {
    static func dotState(for reading: MobileHomeCardReading) -> MobileStatusDot.State {
        switch reading.phase {
        case .connected:
            reading.status.hasData ? .online : .connecting
        case .connecting:
            .connecting
        case .failed, .closed:
            .offline
        }
    }

    static func railColor(for reading: MobileHomeCardReading) -> Color {
        switch reading.phase {
        case .connected: reading.status.hasData ? .rxSuccess : .orange
        case .connecting: .orange
        case .failed, .closed: .red
        }
    }
}

private struct CardHeaderRow: View {
    let machine: RDMachine
    let dotState: MobileStatusDot.State
    let releaseName: String?
    let uptimeSec: Double
    let redacted: RDMachine.RedactedLevel
    let showServerNotes: Bool
    let showRenewalReminder: Bool

    @Environment(\.serverActions) private var actions
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            // Row 1: Status dot, optional flag, and full-width server name on its own line
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                MobileStatusDot(state: dotState)
                    .alignmentGuide(.firstTextBaseline) { d in d[VerticalAlignment.center] + 3 }

                if let flag = machine.countryFlag {
                    Text(flag)
                        .font(.footnote)
                        .fixedSize()
                        .accessibilityHidden(true)
                }

                RedactableText(machine.name, redacted: redacted == .all)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            // Row 2: OS/IP subtitle + optional renewal badge on the left, quick terminal button on the right
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .center, spacing: 6) {
                        CardSubtitleLine(
                            machine: machine,
                            releaseName: releaseName,
                            uptimeSec: uptimeSec,
                            redacted: redacted
                        )

                        if showRenewalReminder, let renewal = machine.renewalBadge() {
                            let tint: Color = switch renewal.urgency {
                            case .expired: .red
                            case .urgent: .orange
                            case .soon: .yellow
                            case .normal: .secondary
                            }
                            Text(renewal.text)
                                .font(.system(size: 10, weight: .semibold).monospacedDigit())
                                .foregroundStyle(renewal.urgency == .soon ? .orange : tint)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(tint.opacity(0.14), in: Capsule())
                                .fixedSize()
                        }
                    }

                    if showServerNotes, !machine.trimmedComment.isEmpty {
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            Image(systemName: "note.text")
                                .font(.system(size: 10))
                                .foregroundStyle(.tertiary)
                            Text(machine.trimmedComment)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }

                Spacer(minLength: 6)

                Button {
                    actions.openTerminal(machine.id)
                } label: {
                    Image(systemName: "terminal")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 30, height: 30)
                        .background(
                            Color.accentColor.opacity(colorScheme == .dark ? 0.18 : 0.10),
                            in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Open Terminal")
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 12)
        .padding(.bottom, 10)
    }
}

private struct CardSubtitleLine: View {
    let machine: RDMachine
    let releaseName: String?
    let uptimeSec: Double
    let redacted: RDMachine.RedactedLevel

    var body: some View {
        if let rawRelease = releaseName {
            let release = shortOSRelease(rawRelease)
            let uptime = uptimeSec > 0 ? String(localized: "up \(RXFormat.duration(uptimeSec))") : ""

            if !release.isEmpty || !uptime.isEmpty {
                HStack(spacing: 5) {
                    OSLogo.view(release: rawRelease, size: 12)
                    if !release.isEmpty, !uptime.isEmpty {
                        FirstThatFits {
                            metaText("\(release) · \(uptime)")
                            metaText(release)
                            metaText(uptime)
                        }
                    } else {
                        metaText(release.isEmpty ? uptime : release)
                    }
                }
            } else {
                addressFallback
            }
        } else {
            addressFallback
        }
    }

    private func metaText(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize()
    }

    private var addressFallback: some View {
        let portSuffix = (machine.remotePort.isEmpty || machine.remotePort == "22") ? "" : ":\(machine.remotePort)"
        return RedactableText("\(machine.remoteAddress)\(portSuffix)", redacted: redacted != .none)
            .font(.caption.monospaced())
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Live Telemetry Body (3 Symmetrical Bars + Compact Footer)

private struct CardLiveBody: View {
    let reading: MobileHomeCardReading
    let machine: RDMachine

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.serverActions) private var actions

    @State private var showsSwap = false
    @State private var showsNetTotals = false

    var body: some View {
        let isConnected = reading.phase == .connected && reading.status.hasData
        Group {
            if isConnected {
                connectedBody(reading.status)
                    .transition(.opacity)
            } else if case let .failed(reason) = reading.phase, !reading.status.hasData {
                offlineBody(reason: reason)
                    .transition(.opacity)
            } else {
                CardConnectingSkeleton()
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: isConnected)
    }

    // MARK: Connected (Compact 3-Column Bar Metrics + Rich Footer)

    @ViewBuilder
    private func connectedBody(_ status: ServerStatus) -> some View {
        let cpu = Double(status.processor.summary.sumUsed)
        let memUsed = status.memoryUsedPercent / 100
        let memCache = status.memory.memTotal > 0 ? status.memoryCacheKB / status.memory.memTotal : 0
        let swapUsed = status.memory.swapTotal > 0 ? status.memory.swapUsed : 0
        let rootDisk = status.fileSystem.elements.first { $0.mountPoint == "/" }
            ?? status.fileSystem.elements.max { $0.percent < $1.percent }

        let coresCaption = status.cores == 1
            ? String(localized: "1 core")
            : String(localized: "\(status.cores) cores")

        let memDetail = status.memory.memTotal > 0
            ? "\(ShortBytes.string(status.memoryUsedKB * 1000))/\(ShortBytes.string(status.memory.memTotal * 1000))"
            : "—"
        let swapUsedBytes = max(0, status.memory.swapTotal - status.memory.swapFree) * 1000
        let swapDetail = "\(ShortBytes.string(swapUsedBytes))/\(ShortBytes.string(status.memory.swapTotal * 1000))"
        let diskDetail = rootDisk.map { "\($0.used)/\($0.size)" } ?? "—"

        VStack(spacing: 0) {
            // Compact 3-column telemetry bars
            HStack(alignment: .top, spacing: 10) {
                metricColumn(
                    title: String(localized: "CPU"),
                    percentText: "\(Int(cpu.rounded()))%",
                    fraction: cpu / 100,
                    secondaryFraction: 0,
                    detail: coresCaption
                )

                metricColumn(
                    title: showsSwap && status.memory.swapTotal > 0
                        ? String(localized: "Swap")
                        : String(localized: "Memory"),
                    percentText: showsSwap && status.memory.swapTotal > 0
                        ? "\(Int((swapUsed * 100).rounded()))%"
                        : "\(Int(status.memoryUsedPercent.rounded()))%",
                    fraction: showsSwap && status.memory.swapTotal > 0 ? swapUsed : memUsed,
                    secondaryFraction: showsSwap && status.memory.swapTotal > 0 ? 0 : memCache,
                    detail: showsSwap && status.memory.swapTotal > 0 ? swapDetail : memDetail
                )
                .contentShape(Rectangle())
                .onTapGesture {
                    guard status.memory.swapTotal > 0 else { return }
                    withAnimation(.snappy(duration: 0.22)) { showsSwap.toggle() }
                }

                metricColumn(
                    title: String(localized: "Disk"),
                    percentText: rootDisk.map { "\(Int($0.percent))%" } ?? "—",
                    fraction: Double(rootDisk?.percent ?? 0) / 100,
                    secondaryFraction: 0,
                    detail: diskDetail,
                    empty: rootDisk == nil
                )
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 10)

            Spacer(minLength: 0)

            Divider()
                .opacity(colorScheme == .dark ? 0.5 : 0.45)
                .padding(.horizontal, 14)

            // Rich single-line footer: Network + Processes + Load average
            footerStrip(status)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private func metricColumn(
        title: String,
        percentText: String,
        fraction: Double,
        secondaryFraction: Double,
        detail: String,
        empty: Bool = false
    ) -> some View {
        let clampedPrimary = min(max(fraction, 0), 1)
        let clampedSecondary = min(max(secondaryFraction, 0), max(0, 1 - clampedPrimary))
        let tint = metricColor(for: clampedPrimary, empty: empty)

        return VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(title)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 2)
                Text(percentText)
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(empty ? .tertiary : .primary)
                    .lineLimit(1)
            }

            MetricCapsuleBar(
                primary: empty ? 0 : clampedPrimary,
                secondary: clampedSecondary,
                tint: tint,
                trackColor: Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.08),
                secondaryOpacity: colorScheme == .dark ? 0.34 : 0.26
            )
            .frame(height: 5)

            Text(detail)
                .font(.system(size: 10).monospacedDigit())
                .foregroundStyle(.tertiary)
                .minimumScaleFactor(0.8)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func metricColor(for fraction: Double, empty: Bool) -> Color {
        if empty { return .secondary }
        if fraction >= 0.85 { return .red }
        if fraction >= 0.65 { return .orange }
        return .accentColor
    }

    @ViewBuilder
    private func footerStrip(_ status: ServerStatus) -> some View {
        let (netUp, netDown, netUpTotal, netDownTotal): (Double, Double, Double, Double) = {
            var physUp = 0, physDown = 0, physUpTotal = 0, physDownTotal = 0
            var allUp = 0, allDown = 0, allUpTotal = 0, allDownTotal = 0
            var hasPhysical = false
            for el in status.network.elements {
                allUp &+= el.txBytesPerSec
                allDown &+= el.rxBytesPerSec
                allUpTotal &+= el.txBytesTotal
                allDownTotal &+= el.rxBytesTotal
                if !NetworkFilter.isVirtual(el.device) {
                    hasPhysical = true
                    physUp &+= el.txBytesPerSec
                    physDown &+= el.rxBytesPerSec
                    physUpTotal &+= el.txBytesTotal
                    physDownTotal &+= el.rxBytesTotal
                }
            }
            if hasPhysical {
                return (Double(physUp), Double(physDown), Double(physUpTotal), Double(physDownTotal))
            }
            return (Double(allUp), Double(allDown), Double(allUpTotal), Double(allDownTotal))
        }()

        let load1 = Double(status.system.load1)
        let load5 = Double(status.system.load5)
        let load15 = Double(status.system.load15)
        let loadRatio = load1 / Double(max(1, status.cores))
        let loadColor: Color = loadRatio >= 1.0 ? .red : (loadRatio >= 0.75 ? .orange : .secondary)
        let procs = status.system.totalProcs

        HStack(alignment: .center, spacing: 8) {
            // Network live rate / cumulative totals (tap to toggle)
            HStack(spacing: 8) {
                if showsNetTotals {
                    netPill(symbol: "arrow.up", text: ShortBytes.string(netUpTotal), active: netUpTotal > 0)
                    netPill(symbol: "arrow.down", text: ShortBytes.string(netDownTotal), active: netDownTotal > 0)
                } else {
                    netPill(symbol: "arrow.up", text: "\(ShortBytes.string(netUp))/s", active: netUp > 0)
                    netPill(symbol: "arrow.down", text: "\(ShortBytes.string(netDown))/s", active: netDown > 0)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture {
                withAnimation(.snappy(duration: 0.2)) { showsNetTotals.toggle() }
            }

            Spacer(minLength: 4)

            // Load average + optional process count, stepping down cleanly without ellipsis
            let load1Text = String(format: "%.2f", load1)
            let loadAllText = String(format: "%.2f · %.2f · %.2f", load1, load5, load15)
            FirstThatFits {
                if procs > 0 {
                    HStack(spacing: 8) {
                        HStack(spacing: 3) {
                            Image(systemName: "cpu")
                                .font(.system(size: 9))
                                .foregroundStyle(.tertiary)
                            Text("\(procs)")
                                .font(.caption2.weight(.medium).monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        .fixedSize()
                        loadText(prefix: String(localized: "Load"), values: loadAllText, color: loadColor)
                    }
                }
                loadText(prefix: String(localized: "Load"), values: loadAllText, color: loadColor)
                loadText(prefix: String(localized: "Load"), values: load1Text, color: loadColor)
                Text(load1Text)
                    .font(.caption2.weight(.medium).monospacedDigit())
                    .foregroundStyle(loadColor)
                    .fixedSize()
            }
        }
    }

    private func netPill(symbol: String, text: String, active: Bool) -> some View {
        HStack(spacing: 3) {
            Image(systemName: symbol)
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(active ? Color.green : Color(uiColor: .tertiaryLabel))
            Text(text)
                .font(.caption2.weight(.medium).monospacedDigit())
                .foregroundStyle(active ? Color.primary : Color.secondary)
                .fixedSize()
        }
    }

    private func loadText(prefix: String, values: String, color: Color) -> some View {
        HStack(spacing: 3) {
            Text(prefix)
                .font(.caption2)
                .foregroundStyle(.tertiary)
            Text(values)
                .font(.caption2.weight(.medium).monospacedDigit())
                .foregroundStyle(color)
        }
        .fixedSize()
    }

    // MARK: Offline

    private func offlineBody(reason: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
                Text(reason)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(
                Color.red.opacity(colorScheme == .dark ? 0.14 : 0.07),
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.red.opacity(0.18), lineWidth: 0.5)
            )
            .padding(.horizontal, 14)
            .padding(.bottom, 10)

            Spacer(minLength: 0)

            Divider()
                .opacity(colorScheme == .dark ? 0.5 : 0.45)
                .padding(.horizontal, 14)

            HStack {
                HStack(spacing: 5) {
                    Circle().fill(Color.red.opacity(0.85)).frame(width: 5.5, height: 5.5)
                    Text("Offline")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.red)
                }
                Spacer()
                Button("Edit Server") {
                    actions.edit(machine.id)
                }
                .font(.caption2.weight(.semibold))
                .foregroundStyle(Color.accentColor)
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

// MARK: - Single-Pass Capsule Metric Track (No GeometryReader)

private struct MetricCapsuleBar: View {
    let primary: Double
    let secondary: Double
    let tint: Color
    let trackColor: Color
    let secondaryOpacity: Double

    var body: some View {
        Canvas(opaque: false, rendersAsynchronously: false) { context, size in
            guard size.width > 0, size.height > 0 else { return }
            let radius = size.height * 0.5
            let track = Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: radius)
            context.fill(track, with: .color(trackColor))

            if secondary > 0.01 {
                let totalW = max(4, size.width * min(1, primary + secondary))
                let secPath = Path(roundedRect: CGRect(x: 0, y: 0, width: totalW, height: size.height), cornerRadius: radius)
                context.fill(secPath, with: .color(tint.opacity(secondaryOpacity)))
            }
            if primary > 0.005 {
                let primW = max(4, size.width * primary)
                let primPath = Path(roundedRect: CGRect(x: 0, y: 0, width: primW, height: size.height), cornerRadius: radius)
                context.fill(primPath, with: .color(tint))
            }
        }
    }
}

// MARK: - Lightweight Connecting Skeleton (Zero GeometryReader, Zero Continuous Shimmer)

private struct CardConnectingSkeleton: View {
    @Environment(\.colorScheme) private var colorScheme

    private var trackColor: Color {
        Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.07)
    }

    private var pillBaseColor: Color {
        Color.primary.opacity(colorScheme == .dark ? 0.09 : 0.065)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 10) {
                skeletonColumn(title: String(localized: "CPU"), detailWidth: 40)
                skeletonColumn(title: String(localized: "Memory"), detailWidth: 56)
                skeletonColumn(title: String(localized: "Disk"), detailWidth: 48)
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 10)

            Spacer(minLength: 0)

            Divider()
                .opacity(colorScheme == .dark ? 0.5 : 0.45)
                .padding(.horizontal, 14)

            HStack(alignment: .center, spacing: 8) {
                HStack(spacing: 8) {
                    networkSkeletonPill(symbol: "arrow.up", width: 38)
                    networkSkeletonPill(symbol: "arrow.down", width: 38)
                }

                Spacer(minLength: 4)

                HStack(spacing: 5) {
                    ProgressView()
                        .controlSize(.mini)
                    Text("Connecting…")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private func skeletonColumn(title: String, detailWidth: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(title)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 2)
                Capsule()
                    .fill(pillBaseColor)
                    .frame(width: 24, height: 11)
            }

            Capsule()
                .fill(trackColor)
                .frame(height: 5)

            Capsule()
                .fill(pillBaseColor)
                .frame(width: detailWidth, height: 9)
                .padding(.vertical, 1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func networkSkeletonPill(symbol: String, width: CGFloat) -> some View {
        HStack(spacing: 3) {
            Image(systemName: symbol)
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(Color(uiColor: .tertiaryLabel))
            Capsule()
                .fill(pillBaseColor)
                .frame(width: width, height: 9)
        }
    }
}

// MARK: - Unmonitored State (No Credentials / Live Status Off)

private struct CardUnmonitoredBody: View {
    let machine: RDMachine
    let liveEnabled: Bool

    @Environment(\.serverActions) private var actions
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: liveEnabled ? "key" : "waveform.path.ecg")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(liveEnabled
                    ? "Add credentials to see live metrics"
                    : "Live status is paused in Settings")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(
                Color(uiColor: .tertiarySystemGroupedBackground).opacity(colorScheme == .dark ? 0.7 : 0.8),
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
            .padding(.horizontal, 14)
            .padding(.bottom, 10)

            Spacer(minLength: 0)

            Divider()
                .opacity(colorScheme == .dark ? 0.5 : 0.45)
                .padding(.horizontal, 14)

            HStack {
                Text(liveEnabled ? String(localized: "No credentials") : String(localized: "Live status paused"))
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.tertiary)
                Spacer()
                if liveEnabled {
                    Button("Edit Server") {
                        actions.edit(machine.id)
                    }
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

// MARK: - Release Name Trimming

/// Condenses verbose `/etc/os-release` names ("Debian GNU/Linux 12 (bookworm)")
/// into clean card-friendly labels ("Debian 12") so subtitles stay crisp without truncation.
private func shortOSRelease(_ raw: String) -> String {
    var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return "" }
    if let paren = text.range(of: " (") {
        text = String(text[..<paren.lowerBound])
    }
    text = text
        .replacingOccurrences(of: " GNU/Linux", with: "")
        .replacingOccurrences(of: " Linux", with: "")
        .replacingOccurrences(of: " LTS", with: "")
        .trimmingCharacters(in: .whitespacesAndNewlines)
    return text
}

// MARK: - Telemetry Card Style (Ring Gauges + Live CPU Sparkline Cockpit)

private struct ServerTelemetryCard: View {
    let machine: RDMachine
    let session: MonitorSession?
    let liveEnabled: Bool
    let redacted: RDMachine.RedactedLevel
    let isSelected: Bool
    let onOpenDetail: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    private var cardShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: 16, style: .continuous)
    }

    var body: some View {
        Group {
            if let session {
                ObservedTelemetryContent(machine: machine, session: session, redacted: redacted)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    CardHeaderRow(
                        machine: machine,
                        dotState: .idle,
                        releaseName: nil,
                        uptimeSec: 0,
                        redacted: redacted,
                        showServerNotes: false,
                        showRenewalReminder: false
                    )
                    CardUnmonitoredBody(machine: machine, liveEnabled: liveEnabled)
                }
            }
        }
        .frame(maxWidth: .infinity, minHeight: 222, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: cardShape)
        .overlay {
            if isSelected {
                cardShape.strokeBorder(Color.accentColor.opacity(0.65), lineWidth: 1.5)
            } else {
                cardShape.strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.07), lineWidth: 0.5)
            }
        }
        .contentShape(cardShape)
        .onTapGesture(perform: onOpenDetail)
        .contextMenu { ServerMenuItems(machine: machine.id) }
    }

    private struct ObservedTelemetryContent: View {
        let machine: RDMachine
        @ObservedObject var session: MonitorSession
        let redacted: RDMachine.RedactedLevel

        var body: some View {
            let reading = MobileHomeCardReading(session)
            let isConnected = reading.phase == .connected && reading.status.hasData
            VStack(alignment: .leading, spacing: 0) {
                CardHeaderRow(
                    machine: machine,
                    dotState: CardHeaderHelper.dotState(for: reading),
                    releaseName: isConnected ? reading.status.system.releaseName : nil,
                    uptimeSec: isConnected ? reading.status.system.uptimeSec : 0,
                    redacted: redacted,
                    showServerNotes: false,
                    showRenewalReminder: false
                )
                TelemetryBody(reading: reading, machine: machine)
            }
        }
    }

    private struct TelemetryBody: View {
        let reading: MobileHomeCardReading
        let machine: RDMachine
        @Environment(\.colorScheme) private var colorScheme
        @Environment(\.serverActions) private var actions

        var body: some View {
            if reading.phase == .connected, reading.status.hasData {
                let status = reading.status
                let cpu = Double(status.processor.summary.sumUsed)
                let mem = status.memoryUsedPercent
                let rootDisk = status.fileSystem.elements.first { $0.mountPoint == "/" }
                    ?? status.fileSystem.elements.max { $0.percent < $1.percent }
                let disk = Double(rootDisk?.percent ?? 0)
                let netUp = Double(status.physicalTransmitPerSecond)
                let netDown = Double(status.physicalReceivePerSecond)
                let coresText = status.cores == 1 ? String(localized: "1 core") : String(localized: "\(status.cores) cores")
                let memDetail = status.memory.memTotal > 0
                    ? "\(ShortBytes.string(status.memoryUsedKB * 1000))/\(ShortBytes.string(status.memory.memTotal * 1000))"
                    : "—"
                let diskDetail = rootDisk.map { "\($0.used)/\($0.size)" } ?? "—"
                let cpuTint = rxUsageColor(cpu, base: .rxAccent)
                let cpuHistory = reading.cpuHistory
                let peakCPU = cpuHistory.max() ?? cpu
                let load1 = Double(status.system.load1)
                let loadRatio = load1 / Double(max(1, status.cores))
                let loadTint: Color = loadRatio >= 1.0 ? .red : (loadRatio >= 0.75 ? .orange : .rxSuccess)
                let loadBadgeText: String = loadRatio >= 1.0
                    ? String(localized: "High Load")
                    : (loadRatio >= 0.75 ? String(localized: "Busy") : String(localized: "Healthy"))

                VStack(spacing: 0) {
                    HStack(spacing: 8) {
                        ringStat(title: String(localized: "CPU"), detail: coresText, percent: cpu, tint: cpuTint)
                        ringStat(title: String(localized: "Memory"), detail: memDetail, percent: mem, tint: rxUsageColor(mem, base: .rxSeries2))
                        ringStat(title: String(localized: "Disk"), detail: diskDetail, percent: disk, tint: rxUsageColor(disk, base: .purple))
                    }
                    .padding(.horizontal, 14)
                    .padding(.bottom, 10)

                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 5) {
                            RXLivePulseDot(color: cpuTint, size: 5.5, isActive: false)
                            Text(String(localized: "CPU Trend"))
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.secondary)
                            Text("· \(Int(peakCPU.rounded()))%")
                                .font(.system(size: 9.5).monospacedDigit())
                                .foregroundStyle(.tertiary)
                            Spacer(minLength: 4)
                            HStack(spacing: 6) {
                                trafficChip("arrow.up", "\(ShortBytes.string(netUp))/s", tint: .rxSeries2, active: netUp > 0)
                                trafficChip("arrow.down", "\(ShortBytes.string(netDown))/s", tint: .rxAccent, active: netDown > 0)
                            }
                        }
                        Sparkline(
                            cpuHistory,
                            maxValue: 100,
                            color: cpuTint,
                            smooth: true,
                            showsLiveDot: true,
                            showsBaseline: true
                        )
                        .frame(height: 32)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.05), lineWidth: 0.5)
                    )
                    .padding(.horizontal, 14)
                    .padding(.bottom, 10)

                    Spacer(minLength: 0)

                    Divider()
                        .opacity(colorScheme == .dark ? 0.5 : 0.45)
                        .padding(.horizontal, 14)

                    HStack(spacing: 8) {
                        HStack(spacing: 4) {
                            Circle().fill(loadTint).frame(width: 5.5, height: 5.5)
                            Text(loadBadgeText)
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(loadTint)
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(loadTint.opacity(0.12), in: Capsule())

                        if status.system.totalProcs > 0 {
                            HStack(spacing: 3) {
                                Image(systemName: "cpu").font(.system(size: 9)).foregroundStyle(.tertiary)
                                Text("\(status.system.totalProcs)")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }

                        Spacer(minLength: 4)

                        Text(String(format: "%.2f · %.2f · %.2f", load1, Double(status.system.load5), Double(status.system.load15)))
                            .font(.caption2.weight(.medium).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            } else if case let .failed(reason) = reading.phase, !reading.status.hasData {
                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.subheadline)
                            .foregroundStyle(.red)
                        Text(reason)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                    .padding(12)
                    .background(Color.red.opacity(colorScheme == .dark ? 0.14 : 0.08), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .strokeBorder(Color.red.opacity(0.18), lineWidth: 0.5)
                    )
                    .padding(.horizontal, 14)

                    Spacer(minLength: 0)

                    Divider()
                        .opacity(colorScheme == .dark ? 0.5 : 0.45)
                        .padding(.horizontal, 14)

                    HStack {
                        HStack(spacing: 5) {
                            Circle().fill(Color.red.opacity(0.85)).frame(width: 5.5, height: 5.5)
                            Text("Offline")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.red)
                        }
                        Spacer()
                        Button("Edit Server") {
                            actions.edit(machine.id)
                        }
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            } else {
                CardConnectingSkeleton()
            }
        }

        private func ringStat(title: String, detail: String, percent: Double, tint: Color) -> some View {
            VStack(spacing: 4) {
                RXRingGauge(
                    fraction: percent / 100,
                    color: tint,
                    lineWidth: 4.2,
                    size: 42,
                    centerText: "\(Int(percent.rounded()))%"
                )
                Text(title)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.primary)
                Text(detail)
                    .font(.system(size: 9.5).monospacedDigit())
                    .foregroundStyle(.tertiary)
                    .minimumScaleFactor(0.8)
                    .lineLimit(1)
            }
            .padding(.vertical, 7)
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity)
            .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        }

        private func trafficChip(_ symbol: String, _ text: String, tint: Color, active: Bool) -> some View {
            HStack(spacing: 2) {
                Image(systemName: symbol)
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(active ? tint : Color(uiColor: .tertiaryLabel))
                Text(text)
                    .font(.system(size: 9.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(active ? .primary : .secondary)
            }
        }
    }
}

// MARK: - Compact High-Density Card Style

private struct ServerCompactCard: View {
    let machine: RDMachine
    let session: MonitorSession?
    let liveEnabled: Bool
    let redacted: RDMachine.RedactedLevel
    let isSelected: Bool
    let onOpenDetail: () -> Void

    @Environment(\.serverActions) private var actions
    @Environment(\.colorScheme) private var colorScheme

    private var cardShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: 14, style: .continuous)
    }

    var body: some View {
        Group {
            if let session {
                ObservedCompactContent(machine: machine, session: session, redacted: redacted)
            } else {
                HStack(spacing: 0) {
                    Capsule()
                        .fill(Color.secondary.opacity(0.30))
                        .frame(width: 3)
                        .padding(.vertical, 10)
                        .padding(.leading, 6)

                    VStack(alignment: .leading, spacing: 0) {
                        compactHeader
                        VStack(spacing: 0) {
                            Spacer(minLength: 0)
                            Text(liveEnabled ? String(localized: "No credentials") : String(localized: "Live status paused"))
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                                .padding(.horizontal, 9)
                            Spacer(minLength: 0)
                            Divider().opacity(0.4).padding(.horizontal, 9)
                            HStack {
                                Text(redacted != .none ? "••••••" : machine.remoteAddress)
                                    .font(.system(size: 9, design: .monospaced))
                                    .foregroundStyle(.tertiary)
                                Spacer(minLength: 2)
                                if liveEnabled {
                                    Button("Edit") { actions.edit(machine.id) }
                                        .font(.system(size: 9.5, weight: .semibold))
                                        .foregroundStyle(Color.accentColor)
                                        .buttonStyle(.plain)
                                }
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 6)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, minHeight: 104, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: cardShape)
        .overlay {
            if isSelected {
                cardShape.strokeBorder(Color.accentColor.opacity(0.65), lineWidth: 1.5)
            } else {
                cardShape.strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.07), lineWidth: 0.5)
            }
        }
        .contentShape(cardShape)
        .onTapGesture(perform: onOpenDetail)
        .contextMenu { ServerMenuItems(machine: machine.id) }
    }

    private var compactHeader: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                if let flag = machine.countryFlag {
                    Text(flag).font(.caption).fixedSize().accessibilityHidden(true)
                }
                RedactableText(machine.name, redacted: redacted == .all)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            HStack {
                Text(redacted != .none ? "••••••" : machine.remoteAddress)
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundStyle(.tertiary)
                Spacer(minLength: 4)
                Button {
                    actions.openTerminal(machine.id)
                } label: {
                    Image(systemName: "terminal")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 22, height: 22)
                        .background(
                            Color.accentColor.opacity(colorScheme == .dark ? 0.18 : 0.10),
                            in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                        )
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Open Terminal")
            }
        }
        .padding(.horizontal, 9)
        .padding(.top, 9)
        .padding(.bottom, 6)
    }

    private struct ObservedCompactContent: View {
        let machine: RDMachine
        @ObservedObject var session: MonitorSession
        let redacted: RDMachine.RedactedLevel
        @Environment(\.serverActions) private var actions
        @Environment(\.colorScheme) private var colorScheme

        var body: some View {
            let reading = MobileHomeCardReading(session)
            HStack(spacing: 0) {
                Capsule()
                    .fill(CardHeaderHelper.railColor(for: reading).opacity(0.85))
                    .frame(width: 3)
                    .padding(.vertical, 10)
                    .padding(.leading, 6)

                VStack(alignment: .leading, spacing: 0) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .firstTextBaseline, spacing: 5) {
                            if let flag = machine.countryFlag {
                                Text(flag).font(.caption).fixedSize().accessibilityHidden(true)
                            }
                            RedactableText(machine.name, redacted: redacted == .all)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.primary)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }

                        HStack {
                            Text(redacted != .none ? "••••••" : machine.remoteAddress)
                                .font(.system(size: 9.5, design: .monospaced))
                                .foregroundStyle(.tertiary)
                            Spacer(minLength: 4)
                            Button {
                                actions.openTerminal(machine.id)
                            } label: {
                                Image(systemName: "terminal")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(Color.accentColor)
                                    .frame(width: 22, height: 22)
                                    .background(
                                        Color.accentColor.opacity(colorScheme == .dark ? 0.18 : 0.10),
                                        in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    )
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Open Terminal")
                        }
                    }
                    .padding(.horizontal, 9)
                    .padding(.top, 9)
                    .padding(.bottom, 6)

                    CompactLiveStrip(reading: reading, machine: machine)
                }
            }
        }
    }

    private struct CompactLiveStrip: View {
        let reading: MobileHomeCardReading
        let machine: RDMachine
        @Environment(\.serverActions) private var actions

        var body: some View {
            if reading.phase == .connected, reading.status.hasData {
                let status = reading.status
                let cpu = Double(status.processor.summary.sumUsed)
                let mem = status.memoryUsedPercent
                let disk = status.primaryDiskUsedPercent
                let up = Double(status.physicalTransmitPerSecond)
                let down = Double(status.physicalReceivePerSecond)
                let load1 = Double(status.system.load1)
                let loadRatio = load1 / Double(max(1, status.cores))
                let loadTint: Color = loadRatio >= 1.0 ? .red : (loadRatio >= 0.75 ? .orange : .secondary)

                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 6) {
                        miniBar("CPU", cpu, base: .rxAccent)
                        miniBar("MEM", mem, base: .rxSeries2)
                        miniBar("DSK", disk, base: .purple)
                    }
                    .padding(.horizontal, 9)
                    .padding(.bottom, 7)

                    Spacer(minLength: 0)

                    Divider().opacity(0.4).padding(.horizontal, 9)

                    HStack(spacing: 4) {
                        Text("↑\(ShortBytes.string(up)) ↓\(ShortBytes.string(down))")
                            .font(.system(size: 9.5, weight: .medium).monospacedDigit())
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 2)
                        Text(String(format: "%.2f", load1))
                            .font(.system(size: 9.5, weight: .semibold).monospacedDigit())
                            .foregroundStyle(loadTint)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(Color(uiColor: .tertiarySystemGroupedBackground), in: Capsule())
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            } else if case let .failed(reason) = reading.phase {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 5) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(.red)
                        Text(reason)
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 5)
                    .background(Color.red.opacity(0.09), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .padding(.horizontal, 9)

                    Spacer(minLength: 0)

                    Divider().opacity(0.4).padding(.horizontal, 9)

                    HStack {
                        Text("Offline")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(.red)
                        Spacer()
                        Button("Edit") { actions.edit(machine.id) }
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                            .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 6) {
                        ForEach(0 ..< 3, id: \.self) { _ in
                            Capsule().fill(Color.primary.opacity(0.08)).frame(height: 4)
                        }
                    }
                    .padding(.horizontal, 9)
                    .padding(.top, 8)

                    Spacer(minLength: 0)

                    Divider().opacity(0.4).padding(.horizontal, 9)

                    HStack(spacing: 5) {
                        ProgressView().controlSize(.mini)
                        Text("Connecting…")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
        }

        private func miniBar(_ label: String, _ percent: Double, base: Color) -> some View {
            let p = max(0, min(1, percent / 100))
            return VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 1) {
                    Text(label)
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(.tertiary)
                    Spacer(minLength: 1)
                    Text("\(Int(percent.rounded()))%")
                        .font(.system(size: 9.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.primary)
                }
                UsageBar(fraction: p, color: rxUsageColor(percent, base: base), height: 4.5)
            }
            .frame(maxWidth: .infinity)
        }
    }
}

// MARK: - Unified Pro Table List Style

private struct MobileServerListTableCard: View {
    let machines: [RDMachine]
    @ObservedObject var live: LiveStatusCenter
    let redacted: RDMachine.RedactedLevel
    let selectedMachine: RDMachine.ID?
    let isWide: Bool
    let isHomeActive: Bool
    let zoomNamespace: Namespace.ID
    let onOpenDetail: (RDMachine.ID) -> Void

    @Environment(\.colorScheme) private var colorScheme

    private var containerShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: 16, style: .continuous)
    }

    var body: some View {
        let headerBg = Color(uiColor: .tertiarySystemGroupedBackground).opacity(0.85)
        return VStack(spacing: 0) {
            if isWide {
                HStack(spacing: 12) {
                    Text(String(localized: "Server"))
                        .frame(minWidth: 185, maxWidth: 240, alignment: .leading)
                    HStack(spacing: 12) {
                        Text(String(localized: "CPU")).frame(width: 78, alignment: .leading)
                        Text(String(localized: "Memory")).frame(width: 78, alignment: .leading)
                        Text(String(localized: "Disk")).frame(width: 78, alignment: .leading)
                        Text(String(localized: "Network")).frame(minWidth: 74, alignment: .trailing)
                    }
                    .frame(maxWidth: .infinity)
                    Spacer().frame(width: 30)
                }
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.tertiary)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(headerBg)

                Divider().opacity(colorScheme == .dark ? 0.5 : 0.45)
            }

            LazyVStack(spacing: 0) {
                ForEach(Array(machines.enumerated()), id: \.element.id) { index, machine in
                    ServerListRowCard(
                        machine: machine,
                        session: live.session(for: machine.id),
                        liveEnabled: live.isEnabled,
                        redacted: redacted,
                        isSelected: selectedMachine == machine.id,
                        isWide: isWide,
                        onOpenDetail: { onOpenDetail(machine.id) }
                    )
                    .refreshVisibleServerStatus(machine.id, active: isHomeActive)
                    .appleZoomSource(id: machine.id, in: zoomNamespace, cornerRadius: 12)

                    if index < machines.count - 1 {
                        Divider()
                            .opacity(colorScheme == .dark ? 0.5 : 0.45)
                            .padding(.leading, 24)
                    }
                }
            }
        }
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: containerShape)
        .clipShape(containerShape)
        .overlay(
            containerShape.strokeBorder(
                Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.07),
                lineWidth: 0.5
            )
        )
    }
}

private struct ServerListRowCard: View {
    let machine: RDMachine
    let session: MonitorSession?
    let liveEnabled: Bool
    let redacted: RDMachine.RedactedLevel
    let isSelected: Bool
    let isWide: Bool
    let onOpenDetail: () -> Void

    @Environment(\.serverActions) private var actions
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let rowBg: Color = isSelected ? Color.accentColor.opacity(colorScheme == .dark ? 0.16 : 0.10) : Color.clear

        Group {
            if let session {
                ObservedRowContent(
                    machine: machine,
                    session: session,
                    redacted: redacted,
                    isWide: isWide
                )
            } else {
                rowLayout(
                    railColor: Color.secondary.opacity(0.30),
                    releaseName: nil,
                    uptimeSec: 0
                ) {
                    Text(liveEnabled ? String(localized: "No credentials") : String(localized: "Live status paused"))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: isWide ? .infinity : nil, alignment: .leading)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(minHeight: 58)
        .background(rowBg, in: Rectangle())
        .contentShape(Rectangle())
        .onTapGesture(perform: onOpenDetail)
        .contextMenu { ServerMenuItems(machine: machine.id) }
    }

    private func rowLayout(
        railColor: Color,
        releaseName: String?,
        uptimeSec: Double,
        @ViewBuilder metrics: () -> some View
    ) -> some View {
        HStack(alignment: .center, spacing: 10) {
            HStack(spacing: 8) {
                Capsule()
                    .fill(railColor)
                    .frame(width: 3, height: 28)
                if let flag = machine.countryFlag {
                    Text(flag).font(.callout).fixedSize().accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 1.5) {
                    RedactableText(machine.name, redacted: redacted == .all)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                    CardSubtitleLine(
                        machine: machine,
                        releaseName: releaseName,
                        uptimeSec: uptimeSec,
                        redacted: redacted
                    )
                }
            }
            .frame(minWidth: isWide ? 185 : 112, maxWidth: isWide ? 240 : .infinity, alignment: .leading)

            if isWide {
                Spacer(minLength: 4)
            }

            metrics()

            Button {
                actions.openTerminal(machine.id)
            } label: {
                Image(systemName: "terminal")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 30, height: 30)
                    .background(
                        Color.accentColor.opacity(colorScheme == .dark ? 0.18 : 0.10),
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                    )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Open Terminal")
        }
    }

    private struct ObservedRowContent: View {
        let machine: RDMachine
        @ObservedObject var session: MonitorSession
        let redacted: RDMachine.RedactedLevel
        let isWide: Bool
        @Environment(\.serverActions) private var actions
        @Environment(\.colorScheme) private var colorScheme

        var body: some View {
            let reading = MobileHomeCardReading(session)
            let isConnected = reading.phase == .connected && reading.status.hasData
            HStack(alignment: .center, spacing: 10) {
                HStack(spacing: 8) {
                    Capsule()
                        .fill(CardHeaderHelper.railColor(for: reading).opacity(0.85))
                        .frame(width: 3, height: 28)
                    if let flag = machine.countryFlag {
                        Text(flag).font(.callout).fixedSize().accessibilityHidden(true)
                    }
                    VStack(alignment: .leading, spacing: 1.5) {
                        RedactableText(machine.name, redacted: redacted == .all)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                        CardSubtitleLine(
                            machine: machine,
                            releaseName: isConnected ? reading.status.system.releaseName : nil,
                            uptimeSec: isConnected ? reading.status.system.uptimeSec : 0,
                            redacted: redacted
                        )
                    }
                }
                .frame(minWidth: isWide ? 185 : 112, maxWidth: isWide ? 240 : .infinity, alignment: .leading)

                if isWide {
                    Spacer(minLength: 4)
                }

                ListLiveColumns(reading: reading, isWide: isWide)

                Button {
                    actions.openTerminal(machine.id)
                } label: {
                    Image(systemName: "terminal")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 30, height: 30)
                        .background(
                            Color.accentColor.opacity(colorScheme == .dark ? 0.18 : 0.10),
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                        )
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Open Terminal")
            }
        }
    }

    private struct ListLiveColumns: View {
        let reading: MobileHomeCardReading
        let isWide: Bool

        var body: some View {
            if reading.phase == .connected, reading.status.hasData {
                let status = reading.status
                let cpu = Double(status.processor.summary.sumUsed)
                let mem = status.memoryUsedPercent
                let disk = status.primaryDiskUsedPercent
                let up = Double(status.physicalTransmitPerSecond)
                let down = Double(status.physicalReceivePerSecond)

                if isWide {
                    HStack(spacing: 12) {
                        listMetric(cpu, base: .rxAccent, sub: "\(status.cores)c")
                        listMetric(mem, base: .rxSeries2, sub: status.memory.memTotal > 0 ? ShortBytes.string(status.memoryUsedKB * 1000) : nil)
                        listMetric(disk, base: .purple, sub: nil)
                        VStack(alignment: .trailing, spacing: 2) {
                            HStack(spacing: 2) {
                                Image(systemName: "arrow.up")
                                    .font(.system(size: 8.5, weight: .bold))
                                    .foregroundStyle(up > 0 ? Color.rxSeries2 : Color.secondary.opacity(0.45))
                                Text("\(ShortBytes.string(up))/s")
                            }
                            .foregroundStyle(up > 0 ? .primary : .secondary)
                            HStack(spacing: 2) {
                                Image(systemName: "arrow.down")
                                    .font(.system(size: 8.5, weight: .bold))
                                    .foregroundStyle(down > 0 ? Color.rxAccent : Color.secondary.opacity(0.45))
                                Text("\(ShortBytes.string(down))/s")
                            }
                            .foregroundStyle(down > 0 ? .primary : .secondary)
                        }
                        .font(.system(size: 10, weight: .medium).monospacedDigit())
                        .frame(minWidth: 74, alignment: .trailing)
                    }
                    .frame(maxWidth: .infinity)
                } else {
                    HStack(spacing: 7) {
                        compactStat("CPU", cpu, base: .rxAccent)
                        compactStat("MEM", mem, base: .rxSeries2)
                        compactStat("DSK", disk, base: .purple)
                    }
                }
            } else if case .failed = reading.phase {
                HStack(spacing: 4) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(.red)
                    Text("Offline")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.red)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color.red.opacity(0.09), in: Capsule())
                .frame(maxWidth: isWide ? .infinity : nil, alignment: .leading)
            } else {
                HStack(spacing: 5) {
                    ProgressView().controlSize(.mini)
                    if isWide {
                        Text("Connecting…")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: isWide ? .infinity : nil, alignment: .leading)
            }
        }

        private func listMetric(_ percent: Double, base: Color, sub: String?) -> some View {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 2) {
                    Text("\(Int(percent.rounded()))%")
                        .font(.caption2.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.primary)
                    Spacer(minLength: 2)
                    if let sub {
                        Text(sub)
                            .font(.system(size: 9).monospacedDigit())
                            .foregroundStyle(.tertiary)
                    }
                }
                UsageBar(fraction: max(0, min(1, percent / 100)), color: rxUsageColor(percent, base: base), height: 4.5)
            }
            .frame(width: 78)
        }

        private func compactStat(_ label: String, _ percent: Double, base: Color) -> some View {
            VStack(alignment: .trailing, spacing: 2) {
                Text(label)
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(.tertiary)
                Text("\(Int(percent.rounded()))%")
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(rxUsageColor(percent, base: .primary))
                UsageBar(fraction: max(0, min(1, percent / 100)), color: rxUsageColor(percent, base: base), height: 3)
                    .frame(width: 32)
            }
            .frame(minWidth: 34, alignment: .trailing)
        }
    }
}

// MARK: - Native Reorder Sheet (iOS / iPadOS)

private struct MobileHomeReorderSheet: View {
    let visibleMachines: [RDMachine]
    let allMachines: [RDMachine]
    let redacted: RDMachine.RedactedLevel

    @ObservedObject private var displayStore = HomeDisplayStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var items: [RDMachine] = []

    var body: some View {
        NavigationStack {
            List {
                ForEach(items) { machine in
                    HStack(spacing: 10) {
                        if let flag = machine.countryFlag {
                            Text(flag).font(.body)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(redacted == .all ? "••••••" : machine.name)
                                .font(.body.weight(.medium))
                                .fixedSize(horizontal: false, vertical: true)
                            if !machine.group.isEmpty {
                                Text(machine.group)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .onMove { source, destination in
                    HapticsPreference.impact()
                    let currentVisible = items
                    items.move(fromOffsets: source, toOffset: destination)
                    displayStore.moveVisible(
                        fromOffsets: source,
                        toOffset: destination,
                        visibleMachines: currentVisible,
                        allMachines: allMachines
                    )
                }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle(String(localized: "Reorder Servers"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "Done")) {
                        dismiss()
                    }
                }
            }
            .onAppear {
                items = visibleMachines
            }
        }
    }
}
