//
//  HomeView.swift
//  Tamio (macOS)
//
//  Redesigned compact, high-density server telemetry cards on macOS:
//  - Crisp header: live status dot, country flag, server title, OS + uptime
//    subtitle, and quick-action icon buttons (Terminal, Files, Monitor).
//  - Compact 3-column bar metrics: CPU, Memory (click to toggle Swap), Disk
//    with animated capsule bars and capacity captions.
//  - Rich single-line footer: live network ↑/↓ (click for cumulative totals),
//    process count, and 1·5·15m load averages.
//  - Animated connecting skeleton matching connected card geometry with zero shift.
//

import Combine
import MachineStatus
import MachineStatusView
import SwiftUI
import TamioDesign
import TamioModule

// MARK: - Home Card Style

private enum HomeCardStyle: String, CaseIterable, Identifiable {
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

    var helpText: String {
        switch self {
        case .standard: String(localized: "Standard Cards (Default)")
        case .telemetry: String(localized: "Telemetry Cards (Live Gauges & Sparkline)")
        case .compact: String(localized: "Compact Dense Grid")
        case .list: String(localized: "Horizontal List Overview")
        }
    }
}

struct HomeView: View {
    @State private var search = ""

    var body: some View {
        HomeContent(search: search)
            .pageChrome()
            .pageToolbar(
                primary: ToolbarAction("New Server", systemImage: "plus", primary: true) {
                    AppRouter.shared.presentNewServer = true
                },
                trailingMetrics: .group,
                search: ($search, "Search servers")
            ) {} trailing: {}
            .rxPlainToolbar {
                ToolbarItem(placement: .navigation) {
                    AlignedWithContent(margin: RX.Space.s4) { HomeGroupSwitcher() }
                }
            }
    }
}

private struct HomeContent: View {
    let search: String

    @EnvironmentObject var store: TamioStore
    @ObservedObject private var live = LiveStatusCenter.shared
    @ObservedObject private var filterStore = HomeGroupFilterStore.shared
    @ObservedObject private var displayStore = HomeDisplayStore.shared
    @StateObject private var orderWatcher = HomeLiveOrderWatcher()
    @AppStorage(HomeCardStyle.storageKey) private var cardStyleRaw: String = HomeCardStyle.standard.rawValue
    @AppStorage(HomeOverviewDashboard.enabledKey) private var showOverviewDashboard = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var stylePickerNamespace
    @State private var selection: RDMachine.ID?
    @State private var inspectorWidth: CGFloat = ServerInspector.width
    @State private var draggingMachineID: RDMachine.ID?
    @State private var dropTargetMachineID: RDMachine.ID?

    private var cardStyle: HomeCardStyle {
        HomeCardStyle(rawValue: cardStyleRaw) ?? .standard
    }

    static func inspectorWidth(forPage width: CGFloat) -> CGFloat {
        min(ServerInspector.width, max(300, width.rounded() - 320 - RX.Space.s4 * 2))
    }

    private var groupFilteredMachines: [RDMachine] {
        filterStore.selection.machines(in: store, search: search)
    }

    private func arrange(_ machines: [RDMachine]) -> (visible: [RDMachine], hiddenOfflineCount: Int) {
        _ = orderWatcher.revision
        return displayStore.arrange(
            machines,
            sessionLookup: { live.session(for: $0) },
            liveEnabled: live.isEnabled
        )
    }

    private var gridColumns: [GridItem] {
        switch cardStyle {
        case .standard:
            [GridItem(.adaptive(minimum: 300, maximum: 430), spacing: 12)]
        case .telemetry:
            [GridItem(.adaptive(minimum: 320, maximum: 460), spacing: 12)]
        case .compact:
            [GridItem(.adaptive(minimum: 235, maximum: 315), spacing: 10)]
        case .list:
            [GridItem(.flexible(), spacing: 0)]
        }
    }

    private func syncOrderWatcher() {
        let sessions = groupFilteredMachines.compactMap { live.session(for: $0.id) }
        let needsPhase = (displayStore.hideOffline && live.isEnabled) || displayStore.sortOrder.tracksSessionPhase
        let needsMetrics = live.isEnabled && displayStore.sortOrder.tracksLiveMetrics
        orderWatcher.bind(sessions: sessions, needsPhase: needsPhase, needsMetrics: needsMetrics)
    }

    var body: some View {
        let allMachines = store.machineGroup.machines
        let groupMachines = groupFilteredMachines
        let arrangedResult = arrange(groupMachines)
        let visibleIDs = arrangedResult.visible.map(\.id)
        HStack(alignment: .top, spacing: 0) {
            ScrollView {
                cardsGrid(allMachines: allMachines, groupMachines: groupMachines, arranged: arrangedResult)
                    .padding(.horizontal, RX.Space.s4)
                    .padding(.top, RX.Space.s2)
                    .padding(.bottom, RX.Space.s6)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minWidth: 320 + RX.Space.s4 * 2, maxWidth: .infinity)

            if let selection, store.machineGroup[selection].isNotPlaceholder() {
                ServerInspector(machine: selection) { self.selection = nil }
                    .frame(width: inspectorWidth)
                    .transition(.move(edge: .trailing).combined(with: .opacity)
                        .animation(.spring(response: 0.3, dampingFraction: 0.9)))
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
            let fitted = Self.inspectorWidth(forPage: width)
            if fitted != inspectorWidth { inspectorWidth = fitted }
        }
        .onAppear { syncOrderWatcher() }
        .onChange(of: store.machineGroup.machines.map(\.id)) { _, ids in
            if let selection, !ids.contains(selection) { self.selection = nil }
            syncOrderWatcher()
        }
        .onChange(of: visibleIDs) { _, ids in
            if displayStore.hideOffline, let selection, !ids.contains(selection) {
                self.selection = nil
            }
        }
        .onChange(of: Set(live.sessions.keys)) { _, _ in syncOrderWatcher() }
        .onChange(of: live.isEnabled) { _, _ in syncOrderWatcher() }
        .onChange(of: displayStore.hideOffline) { _, _ in syncOrderWatcher() }
        .onChange(of: displayStore.sortOrder) { _, _ in syncOrderWatcher() }
        .onChange(of: filterStore.selection) { _, _ in syncOrderWatcher() }
        .onChange(of: search) { _, _ in syncOrderWatcher() }
        .task {
            await MachineGeoLocator.shared.backfillMissingRegions(in: store)
        }
        .background {
            if selection != nil {
                Button("Close Inspector") { selection = nil }
                    .keyboardShortcut(.cancelAction)
                    .hidden()
            }
        }
    }

    @ViewBuilder
    private func cardsGrid(
        allMachines: [RDMachine],
        groupMachines: [RDMachine],
        arranged: (visible: [RDMachine], hiddenOfflineCount: Int)
    ) -> some View {
        if allMachines.isEmpty {
            VStack(spacing: 12) {
                Image(systemName: "server.rack")
                    .font(.system(size: 36))
                    .foregroundStyle(.rxInkTertiary)
                Text("No Servers Yet")
                    .font(.title3.bold())
                Text("Add your first SSH server to monitor live metrics, browse SFTP files, and open Ghostty terminals.")
                    .font(.subheadline)
                    .foregroundStyle(.rxInkSecondary)
                Button("New Server") {
                    AppRouter.shared.presentNewServer = true
                }
                .buttonStyle(.rxPrimary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 80)
        } else {
            if groupMachines.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.title2)
                        .foregroundStyle(.rxInkTertiary)
                    Text("No matching servers")
                        .font(.rxBodyStrong)
                        .foregroundStyle(.rxInkSecondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 72)
            } else {
                let machines = arranged.visible
                let hiddenOfflineCount = arranged.hiddenOfflineCount
                let dashboardSessions = groupMachines.compactMap { live.session(for: $0.id) }
                let redacted = store.machineRedacted
                let showNotes = store.showServerNotes
                let showRenewal = store.showRenewalReminder

                VStack(alignment: .leading, spacing: 14) {
                    if showOverviewDashboard {
                        HomeOverviewDashboard(
                            machines: groupMachines,
                            fleetSize: allMachines.count,
                            sessions: dashboardSessions,
                            onHide: {
                                withAnimation(reduceMotion ? nil : .spring(response: 0.34, dampingFraction: 0.86)) {
                                    showOverviewDashboard = false
                                }
                            }
                        )
                        .transition(.opacity.combined(with: .move(edge: .top)))
                    }

                    HStack(alignment: .center, spacing: 8) {
                        if showOverviewDashboard {
                            HStack(spacing: 7) {
                                Text(String(localized: "Nodes Overview"))
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(.rxInk)
                                Text("\(machines.count)")
                                    .font(.caption2.weight(.semibold).monospacedDigit())
                                    .foregroundStyle(.rxInkSecondary)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(Color.rxPill, in: Capsule())
                            }
                            .padding(.horizontal, 2)
                        } else if live.isEnabled, groupMachines.count > 1 {
                            MacFleetSummaryLine(
                                machines: groupMachines,
                                sessions: dashboardSessions
                            )
                            .padding(.horizontal, 2)
                        }

                        Spacer(minLength: 8)

                        if live.isEnabled {
                            hideOfflineToggle(hiddenCount: hiddenOfflineCount)
                        }
                        sortOrderMenu(allMachines: allMachines)
                        overviewDashboardToggle
                        cardStyleSwitcher
                    }

                    if machines.isEmpty, hiddenOfflineCount > 0 {
                        VStack(spacing: 10) {
                            Image(systemName: "eye.slash")
                                .font(.title2)
                                .foregroundStyle(.rxInkTertiary)
                            Text(String(localized: "All matching servers are offline"))
                                .font(.rxBodyStrong)
                                .foregroundStyle(.rxInkSecondary)
                            Text(String(localized: "\(hiddenOfflineCount) offline servers are currently hidden."))
                                .font(.caption)
                                .foregroundStyle(.rxInkTertiary)
                            Button(String(localized: "Show Offline Servers")) {
                                withAnimation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.86)) {
                                    displayStore.hideOffline = false
                                }
                            }
                            .buttonStyle(.rxPrimary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 64)
                    } else {
                        Group {
                            if cardStyle == .list {
                                MacServerListTableCard(
                                    machines: machines,
                                    allMachines: allMachines,
                                    live: live,
                                    redacted: redacted,
                                    selection: selection,
                                    dropTargetID: $dropTargetMachineID,
                                    draggingID: $draggingMachineID,
                                    onSelect: { id in selection = (selection == id) ? nil : id },
                                    onMove: { sourceID, targetID in
                                        withAnimation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.86)) {
                                            displayStore.move(sourceID: sourceID, to: targetID, visibleMachines: machines, allMachines: allMachines)
                                        }
                                    },
                                    onMoveToTop: { id in
                                        withAnimation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.86)) {
                                            displayStore.moveToTop(id, visibleMachines: machines, allMachines: allMachines)
                                        }
                                    },
                                    onMoveToBottom: { id in
                                        withAnimation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.86)) {
                                            displayStore.moveToBottom(id, visibleMachines: machines, allMachines: allMachines)
                                        }
                                    }
                                )
                            } else {
                                LazyVGrid(
                                    columns: gridColumns,
                                    spacing: cardStyle == .compact ? 10 : 12
                                ) {
                                    ForEach(machines) { machine in
                                        let isDropTarget = dropTargetMachineID == machine.id && draggingMachineID != machine.id
                                        Group {
                                            switch cardStyle {
                                            case .standard:
                                                MacServerStatusCard(
                                                    machine: machine,
                                                    session: live.session(for: machine.id),
                                                    liveEnabled: live.isEnabled,
                                                    redacted: redacted,
                                                    showServerNotes: showNotes,
                                                    showRenewalReminder: showRenewal,
                                                    isSelected: selection == machine.id,
                                                    isDropTarget: isDropTarget,
                                                    onSelect: { selection = (selection == machine.id) ? nil : machine.id },
                                                    onMoveToTop: {
                                                        withAnimation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.86)) {
                                                            displayStore.moveToTop(machine.id, visibleMachines: machines, allMachines: allMachines)
                                                        }
                                                    },
                                                    onMoveToBottom: {
                                                        withAnimation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.86)) {
                                                            displayStore.moveToBottom(machine.id, visibleMachines: machines, allMachines: allMachines)
                                                        }
                                                    }
                                                )
                                            case .telemetry:
                                                MacServerTelemetryCard(
                                                    machine: machine,
                                                    session: live.session(for: machine.id),
                                                    liveEnabled: live.isEnabled,
                                                    redacted: redacted,
                                                    isSelected: selection == machine.id,
                                                    isDropTarget: isDropTarget,
                                                    onSelect: { selection = (selection == machine.id) ? nil : machine.id },
                                                    onMoveToTop: {
                                                        withAnimation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.86)) {
                                                            displayStore.moveToTop(machine.id, visibleMachines: machines, allMachines: allMachines)
                                                        }
                                                    },
                                                    onMoveToBottom: {
                                                        withAnimation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.86)) {
                                                            displayStore.moveToBottom(machine.id, visibleMachines: machines, allMachines: allMachines)
                                                        }
                                                    }
                                                )
                                            case .compact:
                                                MacServerCompactCard(
                                                    machine: machine,
                                                    session: live.session(for: machine.id),
                                                    liveEnabled: live.isEnabled,
                                                    redacted: redacted,
                                                    isSelected: selection == machine.id,
                                                    isDropTarget: isDropTarget,
                                                    onSelect: { selection = (selection == machine.id) ? nil : machine.id },
                                                    onMoveToTop: {
                                                        withAnimation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.86)) {
                                                            displayStore.moveToTop(machine.id, visibleMachines: machines, allMachines: allMachines)
                                                        }
                                                    },
                                                    onMoveToBottom: {
                                                        withAnimation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.86)) {
                                                            displayStore.moveToBottom(machine.id, visibleMachines: machines, allMachines: allMachines)
                                                        }
                                                    }
                                                )
                                            case .list:
                                                EmptyView()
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
                                            .background(Color.rxSurface, in: Capsule())
                                            .overlay(Capsule().strokeBorder(Color.accentColor.opacity(0.5), lineWidth: 1))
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
                                            withAnimation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.86)) {
                                                displayStore.move(sourceID: sourceID, to: machine.id, visibleMachines: machines, allMachines: allMachines)
                                            }
                                            return true
                                        } isTargeted: { targeted in
                                            if targeted {
                                                dropTargetMachineID = machine.id
                                            } else if dropTargetMachineID == machine.id {
                                                dropTargetMachineID = nil
                                            }
                                        }
                                    }
                                }
                            }
                        }
                        .environment(\.rxButtonsTrackHover, machines.count <= 20)
                        .animation(reduceMotion ? nil : .spring(response: 0.34, dampingFraction: 0.86), value: cardStyle)
                    }
                }
                .animation(reduceMotion ? nil : .spring(response: 0.36, dampingFraction: 0.86), value: showOverviewDashboard)
            }
        }
    }

    private func hideOfflineToggle(hiddenCount: Int) -> some View {
        let active = displayStore.hideOffline
        return Button {
            withAnimation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.86)) {
                displayStore.hideOffline.toggle()
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: active ? "eye.slash.fill" : "eye.slash")
                    .font(.system(size: 11, weight: .semibold))
                Text(String(localized: "Hide Offline"))
                    .font(.caption2.weight(.semibold))
                if active, hiddenCount > 0 {
                    Text("\(hiddenCount)")
                        .font(.system(size: 10, weight: .bold).monospacedDigit())
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color.accentColor.opacity(0.22), in: Capsule())
                }
            }
            .foregroundStyle(active ? Color.accentColor : Color.secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                active ? Color.accentColor.opacity(0.14) : Color.rxSurface.opacity(0.65),
                in: Capsule()
            )
            .overlay(
                Capsule().strokeBorder(
                    active ? Color.accentColor.opacity(0.32) : Color.rxHairline,
                    lineWidth: 0.6
                )
            )
        }
        .buttonStyle(.plain)
        .help(active
            ? String(localized: "Show offline servers")
            : String(localized: "Hide offline servers"))
    }

    private func sortOrderMenu(allMachines: [RDMachine]) -> some View {
        Menu {
            ForEach(HomeSortOrder.allCases) { order in
                Button {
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
            if !displayStore.customOrder.isEmpty {
                Divider()
                Button {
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
                    .font(.system(size: 10.5, weight: .semibold))
                Text(displayStore.sortOrder.shortTitle)
                    .font(.caption2.weight(.semibold))
            }
            .foregroundStyle(displayStore.sortOrder == .custom ? Color.secondary : Color.accentColor)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                displayStore.sortOrder == .custom ? Color.rxSurface.opacity(0.65) : Color.accentColor.opacity(0.14),
                in: Capsule()
            )
            .overlay(
                Capsule().strokeBorder(
                    displayStore.sortOrder == .custom ? Color.rxHairline : Color.accentColor.opacity(0.32),
                    lineWidth: 0.6
                )
            )
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help(String(localized: "Sort servers · Drag cards to reorder"))
    }

    private var overviewDashboardToggle: some View {
        Button {
            withAnimation(reduceMotion ? nil : .spring(response: 0.34, dampingFraction: 0.86)) {
                showOverviewDashboard.toggle()
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "globe.asia.australia.fill")
                    .font(.system(size: 11, weight: .semibold))
                Text(String(localized: "Dashboard"))
                    .font(.caption2.weight(.semibold))
            }
            .foregroundStyle(showOverviewDashboard ? Color.accentColor : Color.secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                showOverviewDashboard ? Color.accentColor.opacity(0.14) : Color.rxSurface.opacity(0.65),
                in: Capsule()
            )
            .overlay(
                Capsule().strokeBorder(
                    showOverviewDashboard ? Color.accentColor.opacity(0.32) : Color.rxHairline,
                    lineWidth: 0.6
                )
            )
        }
        .buttonStyle(.plain)
        .help(showOverviewDashboard
            ? String(localized: "Hide Fleet Overview Dashboard")
            : String(localized: "Show Fleet Overview Dashboard"))
    }

    private var cardStyleSwitcher: some View {
        HStack(spacing: 2) {
            ForEach(HomeCardStyle.allCases) { style in
                let active = style == cardStyle
                Button {
                    withAnimation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.84)) {
                        cardStyleRaw = style.rawValue
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: style.systemImage)
                            .font(.system(size: 11, weight: .semibold))
                        if active {
                            Text(style.title)
                                .font(.caption2.weight(.semibold))
                                .transition(.opacity.combined(with: .scale(scale: 0.92)))
                        }
                    }
                    .foregroundStyle(active ? Color.accentColor : Color.secondary)
                    .padding(.horizontal, active ? 9 : 7)
                    .padding(.vertical, 5)
                    .background {
                        if active {
                            Capsule()
                                .fill(Color.accentColor.opacity(0.15))
                                .matchedGeometryEffect(id: "home-card-style-pill", in: stylePickerNamespace)
                        }
                    }
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help(style.helpText)
            }
        }
        .padding(3)
        .background(Color.rxSurface.opacity(0.65), in: Capsule())
        .overlay(Capsule().strokeBorder(Color.rxHairline, lineWidth: 0.5))
    }
}

// MARK: - Fleet Summary Pulse

private struct MacFleetSummaryLine: View {
    let machines: [RDMachine]
    let sessions: [MonitorSession]
    @StateObject private var watcher = Watcher()

    var body: some View {
        let _ = watcher.revision
        let online = sessions.filter { $0.phase == .connected && $0.status.hasData }.count
        let offline = sessions.filter {
            if case .failed = $0.phase { return true }
            return false
        }.count

        HStack(spacing: 7) {
            Circle()
                .fill(online > 0 ? Color.green : (offline > 0 ? Color.red : Color.orange))
                .frame(width: 7, height: 7)
            Text("\(online) of \(machines.count) online")
                .font(.caption.weight(.medium).monospacedDigit())
                .foregroundStyle(.rxInkSecondary)
            if offline > 0 {
                Text("·").foregroundStyle(.rxInkTertiary)
                Text("\(offline) offline")
                    .font(.caption.weight(.medium).monospacedDigit())
                    .foregroundStyle(.red)
            }
        }
        .onAppear { watcher.bind(sessions) }
        .onChange(of: sessions.map(\.id)) { _, _ in watcher.bind(sessions) }
    }

    @MainActor
    private final class Watcher: ObservableObject {
        @Published var revision = 0
        private var boundIDs: [MonitorSession.ID] = []
        private var cancellables = Set<AnyCancellable>()

        func bind(_ sessions: [MonitorSession]) {
            let ids = sessions.map(\.id)
            guard ids != boundIDs else { return }
            boundIDs = ids
            cancellables.removeAll()
            for session in sessions {
                session.$phase
                    .dropFirst()
                    .combineLatest(session.$lastUpdate.map { $0 != nil }.removeDuplicates())
                    .receive(on: DispatchQueue.main)
                    .sink { [weak self] _, _ in self?.revision &+= 1 }
                    .store(in: &cancellables)
            }
        }
    }
}

// MARK: - Redesigned Compact macOS Server Card

/// Removing tracking from a dense grid avoids repeating hover hit tests
/// whenever scrolling or a live reading moves content under the pointer.
private struct HomeCardHover: ViewModifier {
    @Environment(\.rxButtonsTrackHover) private var tracksHover
    @Binding var isHovered: Bool
    var duration = 0.14

    func body(content: Content) -> some View {
        if tracksHover {
            content.onHover { hovering in
                withAnimation(.easeOut(duration: duration)) { isHovered = hovering }
            }
            .onDisappear { isHovered = false }
        } else {
            content
        }
    }
}

/// A session keeps its identity while its readings change in place. The phase and
/// sample time let SwiftUI update the card body from the parent's single subscription.
private struct HomeCardReading: Equatable {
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

private struct MacCardHeaderVisuals {
    let dotColor: Color
    let releaseName: String?
    let uptimeSec: Double
    let lastUpdate: Date?

    static let idle = MacCardHeaderVisuals(dotColor: Color.secondary.opacity(0.4), releaseName: nil, uptimeSec: 0, lastUpdate: nil)

    static func from(_ reading: HomeCardReading) -> MacCardHeaderVisuals {
        let isConnected = reading.phase == .connected && reading.status.hasData
        let color: Color = switch reading.phase {
        case .connected: isConnected ? .green : .orange
        case .connecting: .orange
        case .failed, .closed: .red
        }
        return MacCardHeaderVisuals(
            dotColor: color,
            releaseName: isConnected ? reading.status.system.releaseName : nil,
            uptimeSec: isConnected ? reading.status.system.uptimeSec : 0,
            lastUpdate: reading.lastUpdate
        )
    }

    var lastReading: Text {
        if let lastUpdate {
            Text("Last reading: \(lastUpdate, format: .dateTime.month().day().hour().minute().second())")
        } else {
            Text("Waiting for telemetry…")
        }
    }
}

private struct MacServerStatusCard: View {
    let machine: RDMachine
    let session: MonitorSession?
    let liveEnabled: Bool
    let redacted: RDMachine.RedactedLevel
    let showServerNotes: Bool
    let showRenewalReminder: Bool
    let isSelected: Bool
    let isDropTarget: Bool
    let onSelect: () -> Void
    let onMoveToTop: () -> Void
    let onMoveToBottom: () -> Void

    @Environment(\.serverActions) private var actions
    @State private var isHovered = false

    private var cardShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: RX.Radius.card, style: .continuous)
    }

    var body: some View {
        Group {
            if let session {
                ObservedCard(
                    machine: machine,
                    session: session,
                    redacted: redacted,
                    showServerNotes: showServerNotes,
                    showRenewalReminder: showRenewalReminder,
                    isHovered: isHovered,
                    isSelected: isSelected
                )
            } else {
                StaticCard(
                    machine: machine,
                    liveEnabled: liveEnabled,
                    redacted: redacted,
                    showServerNotes: showServerNotes,
                    showRenewalReminder: showRenewalReminder,
                    isHovered: isHovered,
                    isSelected: isSelected
                )
            }
        }
        .frame(maxWidth: .infinity, minHeight: 138, maxHeight: .infinity, alignment: .topLeading)
        .rxCard()
        .overlay {
            if isDropTarget {
                cardShape.strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
            } else if isSelected {
                cardShape.strokeBorder(Color.accentColor.opacity(0.75), lineWidth: 1.5)
            } else if isHovered {
                cardShape.strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.75)
            }
        }
        .contentShape(cardShape)
        .modifier(HomeCardHover(isHovered: $isHovered))
        .refreshVisibleServerStatus(machine.id)
        .onTapGesture(perform: onSelect)
        .contextMenu {
            ServerContextMenu(machine: machine.id)
            Divider()
            Button { onMoveToTop() } label: {
                Label(String(localized: "Move to Top"), systemImage: "arrow.up.to.line")
            }
            Button { onMoveToBottom() } label: {
                Label(String(localized: "Move to Bottom"), systemImage: "arrow.down.to.line")
            }
        }
    }

    /// Single `MonitorSession` observer per card instead of 3 separate subscriptions.
    private struct ObservedCard: View {
        let machine: RDMachine
        @ObservedObject var session: MonitorSession
        let redacted: RDMachine.RedactedLevel
        let showServerNotes: Bool
        let showRenewalReminder: Bool
        let isHovered: Bool
        let isSelected: Bool

        var body: some View {
            let reading = HomeCardReading(session)
            VStack(alignment: .leading, spacing: 0) {
                MacCardHeaderRow(
                    machine: machine,
                    visuals: .from(reading),
                    redacted: redacted,
                    showServerNotes: showServerNotes,
                    showRenewalReminder: showRenewalReminder,
                    isHovered: isHovered,
                    isSelected: isSelected
                )
                MacCardLiveBody(reading: reading, machine: machine)
            }
        }
    }

    private struct StaticCard: View {
        let machine: RDMachine
        let liveEnabled: Bool
        let redacted: RDMachine.RedactedLevel
        let showServerNotes: Bool
        let showRenewalReminder: Bool
        let isHovered: Bool
        let isSelected: Bool
        @Environment(\.serverActions) private var actions

        var body: some View {
            VStack(alignment: .leading, spacing: 0) {
                MacCardHeaderRow(
                    machine: machine,
                    visuals: .idle,
                    redacted: redacted,
                    showServerNotes: showServerNotes,
                    showRenewalReminder: showRenewalReminder,
                    isHovered: isHovered,
                    isSelected: isSelected
                )
                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    HStack(spacing: 8) {
                        Image(systemName: liveEnabled ? "key" : "waveform.path.ecg")
                            .font(.caption)
                            .foregroundStyle(.rxInkSecondary)
                        Text(liveEnabled
                            ? "Add credentials to see live metrics"
                            : "Live status is paused in Settings")
                            .font(.caption)
                            .foregroundStyle(.rxInkSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(Color.rxSurfaceSunken.opacity(0.65), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .padding(.horizontal, 14)
                    .padding(.bottom, 10)

                    Spacer(minLength: 0)

                    Divider()
                        .opacity(0.45)
                        .padding(.horizontal, 14)

                    HStack(spacing: 8) {
                        Text(liveEnabled ? String(localized: "No credentials") : String(localized: "Live status paused"))
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.rxInkTertiary)
                        Spacer(minLength: 4)
                        if liveEnabled {
                            Button(String(localized: "Edit Server")) {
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
    }
}

private struct MacCardHeaderRow: View {
    let machine: RDMachine
    let visuals: MacCardHeaderVisuals
    let redacted: RDMachine.RedactedLevel
    let showServerNotes: Bool
    let showRenewalReminder: Bool
    let isHovered: Bool
    let isSelected: Bool
    @Environment(\.serverActions) private var actions

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    // A pulse on every card keeps the grid rendering even at rest.
                    RXLivePulseDot(color: visuals.dotColor, size: 7, isActive: false)
                        .help(visuals.lastReading)
                    if let flag = machine.countryFlag {
                        Text(flag).font(.footnote).fixedSize()
                    }
                    Text(redacted == .all ? "••••••" : machine.name)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(.rxInk)
                        .lineLimit(1)

                    if showRenewalReminder,
                       let renewal = machine.renewalBadge()
                    {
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
                            .padding(.vertical, 1.5)
                            .background(tint.opacity(0.14), in: Capsule())
                            .fixedSize()
                            .help(renewalTooltip(for: machine))
                    }
                }
                MacCardSubtitle(
                    machine: machine,
                    releaseName: visuals.releaseName,
                    uptimeSec: visuals.uptimeSec,
                    redacted: redacted
                )

                if showServerNotes, !machine.trimmedComment.isEmpty {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Image(systemName: "note.text")
                            .font(.system(size: 9.5))
                            .foregroundStyle(.rxInkTertiary)
                        Text(machine.trimmedComment)
                            .font(.caption2)
                            .foregroundStyle(.rxInkSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.top, 2)
                }
            }

            Spacer(minLength: 6)

            HStack(spacing: 4) {
                homeQuickIconButton("terminal", help: "Open Terminal") {
                    actions.openTerminal(machine.id)
                }
                homeQuickIconButton("folder", help: "Open Files") {
                    actions.openFiles(machine.id)
                }
                homeQuickIconButton("waveform.path.ecg", help: "Open Monitor") {
                    actions.openMonitor(machine.id)
                }
            }
            .opacity(isHovered || isSelected ? 1 : 0.72)
        }
        .padding(.horizontal, 14)
        .padding(.top, 12)
        .padding(.bottom, 10)
    }

    private func renewalTooltip(for machine: RDMachine) -> String {
        var parts: [String] = []
        if let date = machine.renewalDate {
            parts.append(date.formatted(date: .abbreviated, time: .omitted))
        }
        parts.append(machine.renewalCycle.localizedTitle)
        if !machine.formattedRenewalPrice.isEmpty {
            parts.append(machine.formattedRenewalPrice)
        }
        return parts.joined(separator: " · ")
    }
}

private struct MacCardSubtitle: View {
    let machine: RDMachine
    let releaseName: String?
    let uptimeSec: Double
    let redacted: RDMachine.RedactedLevel

    var body: some View {
        if let releaseName {
            let release = cleanRelease(releaseName)
            let uptime = uptimeSec > 0 ? String(localized: "up \(RXFormat.duration(uptimeSec))") : ""
            let text = [release, uptime].filter { !$0.isEmpty }.joined(separator: " · ")
            Text(text.isEmpty ? addressString : text)
                .font(.caption)
                .foregroundStyle(.rxInkSecondary)
                .lineLimit(1)
        } else {
            Text(addressString)
                .font(.caption.monospaced())
                .foregroundStyle(.rxInkSecondary)
                .lineLimit(1)
        }
    }

    private var addressString: String {
        if redacted != .none { return "••••••" }
        let port = (machine.remotePort.isEmpty || machine.remotePort == "22") ? "" : ":\(machine.remotePort)"
        return "\(machine.remoteAddress)\(port)"
    }

    private func cleanRelease(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let paren = s.range(of: " (") { s = String(s[..<paren.lowerBound]) }
        return s.replacingOccurrences(of: " GNU/Linux", with: "")
            .replacingOccurrences(of: " Linux", with: "")
            .replacingOccurrences(of: " LTS", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

private struct MacCardLiveBody: View {
    let reading: HomeCardReading
    let machine: RDMachine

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
                MacCardConnectingSkeleton()
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.25), value: isConnected)
    }

    @ViewBuilder
    private func connectedBody(_ status: ServerStatus) -> some View {
        let cpu = Double(status.processor.summary.sumUsed)
        let memUsed = status.memoryUsedPercent / 100
        let memCache = status.memory.memTotal > 0 ? status.memoryCacheKB / status.memory.memTotal : 0
        let swapUsed = status.memory.swapTotal > 0 ? status.memory.swapUsed : 0
        let rootDisk = status.fileSystem.elements.first { $0.mountPoint == "/" }
            ?? status.fileSystem.elements.max { $0.percent < $1.percent }

        let coresCaption = status.cores == 1 ? String(localized: "1 core") : String(localized: "\(status.cores) cores")
        let memDetail = status.memory.memTotal > 0
            ? "\(ShortBytes.string(status.memoryUsedKB * 1000))/\(ShortBytes.string(status.memory.memTotal * 1000))"
            : "—"
        let swapUsedBytes = max(0, status.memory.swapTotal - status.memory.swapFree) * 1000
        let swapDetail = "\(ShortBytes.string(swapUsedBytes))/\(ShortBytes.string(status.memory.swapTotal * 1000))"
        let diskDetail = rootDisk.map { "\($0.used)/\($0.size)" } ?? "—"

        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 10) {
                metricColumn(
                    title: String(localized: "CPU"),
                    percentText: "\(Int(cpu.rounded()))%",
                    fraction: cpu / 100,
                    secondaryFraction: 0,
                    detail: coresCaption
                )

                metricColumn(
                    title: showsSwap && status.memory.swapTotal > 0 ? String(localized: "Swap") : String(localized: "Memory"),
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
                    withAnimation(.snappy(duration: 0.2)) { showsSwap.toggle() }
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
                .opacity(0.45)
                .padding(.horizontal, 14)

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
        let p = min(max(fraction, 0), 1)
        let s = min(max(secondaryFraction, 0), max(0, 1 - p))
        let tint: Color = empty ? .secondary : (p >= 0.85 ? .red : (p >= 0.65 ? .orange : .accentColor))

        return VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(title)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.rxInkSecondary)
                Spacer(minLength: 2)
                Text(percentText)
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(empty ? .rxInkTertiary : .rxInk)
            }

            MacMetricCapsuleBar(
                primary: empty ? 0 : p,
                secondary: s,
                tint: tint
            )
            .frame(height: 5)

            Text(detail)
                .font(.system(size: 10).monospacedDigit())
                .foregroundStyle(.rxInkTertiary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func footerStrip(_ status: ServerStatus) -> some View {
        let physicalNet = status.network.elements.filter { !NetworkFilter.isVirtual($0.device) }
        let netUp = Double(physicalNet.map(\.txBytesPerSec).reduce(0, +))
        let netDown = Double(physicalNet.map(\.rxBytesPerSec).reduce(0, +))
        let netUpTotal = Double(physicalNet.map(\.txBytesTotal).reduce(0, +))
        let netDownTotal = Double(physicalNet.map(\.rxBytesTotal).reduce(0, +))

        let load1 = Double(status.system.load1)
        let load5 = Double(status.system.load5)
        let load15 = Double(status.system.load15)
        let loadRatio = load1 / Double(max(1, status.cores))
        let loadColor: Color = loadRatio >= 1.0 ? .red : (loadRatio >= 0.75 ? .orange : .secondary)

        return HStack(spacing: 8) {
            HStack(spacing: 8) {
                netPill("arrow.up", showsNetTotals ? ShortBytes.string(netUpTotal) : "\(ShortBytes.string(netUp))/s", active: (showsNetTotals ? netUpTotal : netUp) > 0)
                netPill("arrow.down", showsNetTotals ? ShortBytes.string(netDownTotal) : "\(ShortBytes.string(netDown))/s", active: (showsNetTotals ? netDownTotal : netDown) > 0)
            }
            .contentShape(Rectangle())
            .onTapGesture {
                withAnimation(.snappy(duration: 0.2)) { showsNetTotals.toggle() }
            }

            Spacer(minLength: 4)

            if status.system.totalProcs > 0 {
                HStack(spacing: 3) {
                    Image(systemName: "cpu").font(.system(size: 9)).foregroundStyle(.rxInkTertiary)
                    Text("\(status.system.totalProcs)").font(.caption2.monospacedDigit()).foregroundStyle(.rxInkSecondary)
                }
            }

            Text(String(format: "%.2f · %.2f · %.2f", load1, load5, load15))
                .font(.caption2.weight(.medium).monospacedDigit())
                .foregroundStyle(loadColor)
                .lineLimit(1)
        }
    }

    private func netPill(_ icon: String, _ text: String, active: Bool) -> some View {
        HStack(spacing: 3) {
            Image(systemName: icon)
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(active ? Color.green : Color.secondary.opacity(0.5))
            Text(text)
                .font(.caption2.weight(.medium).monospacedDigit())
                .foregroundStyle(active ? .rxInk : .rxInkSecondary)
                .contentTransition(.numericText())
        }
    }

    private func offlineBody(reason: String) -> some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
                Text(reason)
                    .font(.caption)
                    .foregroundStyle(.rxInkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.red.opacity(0.16), lineWidth: 0.5)
            )
            .padding(.horizontal, 14)
            .padding(.bottom, 10)

            Spacer(minLength: 0)

            Divider()
                .opacity(0.45)
                .padding(.horizontal, 14)

            HStack(spacing: 8) {
                HStack(spacing: 5) {
                    Circle()
                        .fill(Color.red.opacity(0.85))
                        .frame(width: 5.5, height: 5.5)
                    Text("Offline")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.red)
                }
                Spacer(minLength: 4)
                Button(String(localized: "Edit Server")) {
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

private struct MacMetricCapsuleBar: View {
    let primary: Double
    let secondary: Double
    let tint: Color

    var body: some View {
        Canvas(opaque: false, rendersAsynchronously: false) { context, size in
            guard size.width > 0, size.height > 0 else { return }
            let radius = size.height * 0.5
            let track = Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: radius)
            context.fill(track, with: .color(Color.primary.opacity(0.09)))
            if secondary > 0.01 {
                let secW = max(4, size.width * min(1, primary + secondary))
                let secPath = Path(roundedRect: CGRect(x: 0, y: 0, width: secW, height: size.height), cornerRadius: radius)
                context.fill(secPath, with: .color(tint.opacity(0.28)))
            }
            if primary > 0.005 {
                let primW = max(4, size.width * primary)
                let primPath = Path(roundedRect: CGRect(x: 0, y: 0, width: primW, height: size.height), cornerRadius: radius)
                context.fill(primPath, with: .color(tint))
            }
        }
    }
}

private struct MacCardConnectingSkeleton: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shimmer = false

    var body: some View {
        let pulseOpacity = shimmer ? 0.85 : 0.38
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 10) {
                col(String(localized: "CPU"), width: 40, opacity: pulseOpacity)
                col(String(localized: "Memory"), width: 56, opacity: pulseOpacity)
                col(String(localized: "Disk"), width: 48, opacity: pulseOpacity)
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 10)

            Spacer(minLength: 0)

            Divider().opacity(0.45).padding(.horizontal, 14)

            HStack(spacing: 8) {
                Capsule().fill(Color.primary.opacity(0.09)).frame(width: 44, height: 9).opacity(pulseOpacity)
                Capsule().fill(Color.primary.opacity(0.09)).frame(width: 44, height: 9).opacity(pulseOpacity)
                Spacer()
                ProgressView().controlSize(.mini)
                Text("Connecting…").font(.caption2).foregroundStyle(.rxInkSecondary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 1.05).repeatForever(autoreverses: true)) { shimmer = true }
        }
        .onDisappear { shimmer = false }
    }

    private func col(_ title: String, width: CGFloat, opacity: Double) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(title).font(.caption2.weight(.medium)).foregroundStyle(.rxInkSecondary)
                Spacer()
                Capsule().fill(Color.primary.opacity(0.09)).frame(width: 24, height: 10).opacity(opacity)
            }
            Capsule().fill(Color.primary.opacity(0.08)).frame(height: 5).opacity(opacity)
            Capsule().fill(Color.primary.opacity(0.09)).frame(width: width, height: 9).opacity(opacity)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Telemetry Card Style (Ring Gauges + Live CPU Sparkline Cockpit)

private struct MacServerTelemetryCard: View {
    let machine: RDMachine
    let session: MonitorSession?
    let liveEnabled: Bool
    let redacted: RDMachine.RedactedLevel
    let isSelected: Bool
    let isDropTarget: Bool
    let onSelect: () -> Void
    let onMoveToTop: () -> Void
    let onMoveToBottom: () -> Void

    @Environment(\.serverActions) private var actions
    @State private var isHovered = false

    private var cardShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: RX.Radius.card, style: .continuous)
    }

    var body: some View {
        Group {
            if let session {
                ObservedTelemetryCard(
                    machine: machine,
                    session: session,
                    redacted: redacted,
                    isHovered: isHovered,
                    isSelected: isSelected
                )
            } else {
                StaticTelemetryCard(
                    machine: machine,
                    liveEnabled: liveEnabled,
                    redacted: redacted,
                    isHovered: isHovered,
                    isSelected: isSelected
                )
            }
        }
        .frame(maxWidth: .infinity, minHeight: 222, maxHeight: .infinity, alignment: .topLeading)
        .rxCard()
        .overlay {
            if isDropTarget {
                cardShape.strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
            } else if isSelected {
                cardShape.strokeBorder(Color.accentColor.opacity(0.75), lineWidth: 1.5)
            } else if isHovered {
                cardShape.strokeBorder(Color.primary.opacity(0.16), lineWidth: 0.75)
            }
        }
        .offset(y: isHovered ? -1 : 0)
        .contentShape(cardShape)
        .modifier(HomeCardHover(isHovered: $isHovered))
        .refreshVisibleServerStatus(machine.id)
        .onTapGesture(perform: onSelect)
        .contextMenu {
            ServerContextMenu(machine: machine.id)
            Divider()
            Button { onMoveToTop() } label: {
                Label(String(localized: "Move to Top"), systemImage: "arrow.up.to.line")
            }
            Button { onMoveToBottom() } label: {
                Label(String(localized: "Move to Bottom"), systemImage: "arrow.down.to.line")
            }
        }
    }

    private struct TelemetryHeader: View {
        let machine: RDMachine
        let visuals: MacCardHeaderVisuals
        let redacted: RDMachine.RedactedLevel
        let isHovered: Bool
        let isSelected: Bool
        @Environment(\.serverActions) private var actions

        var body: some View {
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .center, spacing: 5) {
                        RXLivePulseDot(color: visuals.dotColor, size: 7, isActive: false)
                            .help(visuals.lastReading)
                        if let flag = machine.countryFlag {
                            Text(flag).font(.footnote).fixedSize()
                        }
                        Text(redacted == .all ? "••••••" : machine.name)
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(.rxInk)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    MacCardSubtitle(
                        machine: machine,
                        releaseName: visuals.releaseName,
                        uptimeSec: visuals.uptimeSec,
                        redacted: redacted
                    )
                }

                Spacer(minLength: 4)

                HStack(spacing: 4) {
                    homeQuickIconButton("terminal", help: "Open Terminal") { actions.openTerminal(machine.id) }
                    homeQuickIconButton("folder", help: "Open Files") { actions.openFiles(machine.id) }
                    homeQuickIconButton("waveform.path.ecg", help: "Open Monitor") { actions.openMonitor(machine.id) }
                }
                .opacity(isHovered || isSelected ? 1 : 0.72)
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 10)
        }
    }

    private struct ObservedTelemetryCard: View {
        let machine: RDMachine
        @ObservedObject var session: MonitorSession
        let redacted: RDMachine.RedactedLevel
        let isHovered: Bool
        let isSelected: Bool

        var body: some View {
            let reading = HomeCardReading(session)
            VStack(alignment: .leading, spacing: 0) {
                TelemetryHeader(
                    machine: machine,
                    visuals: .from(reading),
                    redacted: redacted,
                    isHovered: isHovered,
                    isSelected: isSelected
                )
                TelemetryBody(reading: reading, machine: machine)
            }
        }
    }

    private struct StaticTelemetryCard: View {
        let machine: RDMachine
        let liveEnabled: Bool
        let redacted: RDMachine.RedactedLevel
        let isHovered: Bool
        let isSelected: Bool
        @Environment(\.serverActions) private var actions

        var body: some View {
            VStack(alignment: .leading, spacing: 0) {
                TelemetryHeader(
                    machine: machine,
                    visuals: .idle,
                    redacted: redacted,
                    isHovered: isHovered,
                    isSelected: isSelected
                )
                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    VStack(spacing: 8) {
                        Image(systemName: liveEnabled ? "key.fill" : "waveform.path.ecg")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(.rxInkTertiary)
                        Text(liveEnabled ? "Add credentials to see live metrics" : "Live status is paused in Settings")
                            .font(.caption)
                            .foregroundStyle(.rxInkSecondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 18)
                    .padding(.horizontal, 12)
                    .background(Color.rxSurfaceSunken.opacity(0.65), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .padding(.horizontal, 14)

                    Spacer(minLength: 0)

                    Divider().opacity(0.45).padding(.horizontal, 14)

                    HStack {
                        Text(liveEnabled ? String(localized: "No credentials") : String(localized: "Live status paused"))
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.rxInkTertiary)
                        Spacer()
                        if liveEnabled {
                            Button(String(localized: "Edit Server")) {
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
    }

    private struct TelemetryBody: View {
        let reading: HomeCardReading
        let machine: RDMachine
        @Environment(\.serverActions) private var actions

        var body: some View {
            if reading.phase == .connected, reading.status.hasData {
                let status = reading.status
                let cpu = Double(status.processor.summary.sumUsed)
                let mem = status.memoryUsedPercent
                let rootDisk = status.fileSystem.elements.first { $0.mountPoint == "/" }
                    ?? status.fileSystem.elements.max { $0.percent < $1.percent }
                let disk = Double(rootDisk?.percent ?? 0)
                let netDown = Double(status.physicalReceivePerSecond)
                let netUp = Double(status.physicalTransmitPerSecond)
                let coresText = status.cores == 1 ? String(localized: "1 core") : String(localized: "\(status.cores) cores")
                let memDetail = status.memory.memTotal > 0
                    ? "\(ShortBytes.string(status.memoryUsedKB * 1000))/\(ShortBytes.string(status.memory.memTotal * 1000))"
                    : "—"
                let diskDetail = rootDisk.map { "\($0.used)/\($0.size)" } ?? "—"
                let cpuTint = rxUsageColor(cpu, base: .rxAccent)
                let peakCPU = reading.cpuHistory.max() ?? cpu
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
                        HStack(spacing: 6) {
                            RXLivePulseDot(color: cpuTint, size: 5.5, isActive: false)
                            Text(String(localized: "CPU Trend"))
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.rxInkSecondary)
                            Text("· \(Int(peakCPU.rounded()))% max")
                                .font(.system(size: 9.5).monospacedDigit())
                                .foregroundStyle(.rxInkTertiary)
                            Spacer(minLength: 4)
                            HStack(spacing: 6) {
                                trafficChip("arrow.up", "\(ShortBytes.string(netUp))/s", tint: .rxSeries2, active: netUp > 0)
                                trafficChip("arrow.down", "\(ShortBytes.string(netDown))/s", tint: .rxAccent, active: netDown > 0)
                            }
                        }
                        Sparkline(
                            reading.cpuHistory,
                            maxValue: 100,
                            color: cpuTint,
                            smooth: true,
                            showsLiveDot: true,
                            showsBaseline: true
                        )
                        .frame(height: 34)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(Color.rxSurfaceSunken.opacity(0.75), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Color.rxHairline.opacity(0.65), lineWidth: 0.5)
                    )
                    .padding(.horizontal, 14)
                    .padding(.bottom, 10)

                    Spacer(minLength: 0)

                    Divider().opacity(0.45).padding(.horizontal, 14)

                    HStack(spacing: 8) {
                        HStack(spacing: 4) {
                            Circle().fill(loadTint).frame(width: 5.5, height: 5.5)
                            Text(loadBadgeText)
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(loadTint)
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(loadTint.opacity(0.12), in: Capsule())

                        if status.system.totalProcs > 0 {
                            HStack(spacing: 3) {
                                Image(systemName: "cpu").font(.system(size: 9)).foregroundStyle(.rxInkTertiary)
                                Text("\(status.system.totalProcs)")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.rxInkSecondary)
                            }
                        }

                        Spacer(minLength: 4)

                        Text(String(format: "%.2f · %.2f · %.2f", load1, Double(status.system.load5), Double(status.system.load15)))
                            .font(.caption2.weight(.medium).monospacedDigit())
                            .foregroundStyle(.rxInkSecondary)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            } else if case let .failed(reason) = reading.phase, !reading.status.hasData {
                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.subheadline)
                                .foregroundStyle(.red)
                            Text(reason)
                                .font(.caption)
                                .foregroundStyle(.rxInkSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                        }
                    }
                    .padding(12)
                    .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Color.red.opacity(0.16), lineWidth: 0.5)
                    )
                    .padding(.horizontal, 14)

                    Spacer(minLength: 0)

                    Divider().opacity(0.45).padding(.horizontal, 14)

                    HStack {
                        HStack(spacing: 5) {
                            Circle().fill(Color.red.opacity(0.85)).frame(width: 5.5, height: 5.5)
                            Text("Offline")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.red)
                        }
                        Spacer()
                        Button(String(localized: "Edit Server")) {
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
                TelemetryConnectingSkeleton()
            }
        }

        private func ringStat(title: String, detail: String, percent: Double, tint: Color) -> some View {
            HStack(spacing: 7) {
                RXRingGauge(
                    fraction: percent / 100,
                    color: tint,
                    lineWidth: 4.2,
                    size: 40,
                    centerText: "\(Int(percent.rounded()))%"
                )
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.rxInk)
                    Text(detail)
                        .font(.system(size: 9.5).monospacedDigit())
                        .foregroundStyle(.rxInkTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity)
            .background(Color.rxSurfaceSunken.opacity(0.55), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        }

        private func trafficChip(_ symbol: String, _ text: String, tint: Color, active: Bool) -> some View {
            HStack(spacing: 2.5) {
                Image(systemName: symbol)
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(active ? tint : .rxInkTertiary)
                Text(text)
                    .font(.system(size: 9.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(active ? .rxInk : .rxInkSecondary)
                    .contentTransition(.numericText())
            }
        }
    }

    private struct TelemetryConnectingSkeleton: View {
        @State private var shimmer = false

        var body: some View {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    ForEach(0 ..< 3, id: \.self) { _ in
                        HStack(spacing: 7) {
                            Circle()
                                .stroke(Color.primary.opacity(0.10), lineWidth: 4)
                                .frame(width: 38, height: 38)
                                .opacity(shimmer ? 0.9 : 0.4)
                            VStack(alignment: .leading, spacing: 4) {
                                Capsule().fill(Color.primary.opacity(0.10)).frame(width: 28, height: 8)
                                Capsule().fill(Color.primary.opacity(0.08)).frame(width: 38, height: 7)
                            }
                            .opacity(shimmer ? 0.9 : 0.4)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .frame(maxWidth: .infinity)
                        .background(Color.rxSurfaceSunken.opacity(0.55), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    }
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 10)

                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.rxSurfaceSunken.opacity(0.65))
                    .frame(height: 62)
                    .opacity(shimmer ? 0.95 : 0.55)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 10)

                Spacer(minLength: 0)

                Divider().opacity(0.45).padding(.horizontal, 14)

                HStack {
                    ProgressView().controlSize(.mini)
                    Text("Connecting…")
                        .font(.caption2)
                        .foregroundStyle(.rxInkSecondary)
                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .onAppear {
                withAnimation(.easeInOut(duration: 1.0).repeatForever(autoreverses: true)) { shimmer = true }
            }
        }
    }
}

// MARK: - Compact High-Density Card Style

private struct MacServerCompactCard: View {
    let machine: RDMachine
    let session: MonitorSession?
    let liveEnabled: Bool
    let redacted: RDMachine.RedactedLevel
    let isSelected: Bool
    let isDropTarget: Bool
    let onSelect: () -> Void
    let onMoveToTop: () -> Void
    let onMoveToBottom: () -> Void

    @Environment(\.serverActions) private var actions
    @State private var isHovered = false

    private var cardShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
    }

    var body: some View {
        Group {
            if let session {
                ObservedCompact(
                    machine: machine,
                    session: session,
                    redacted: redacted,
                    isHovered: isHovered,
                    isSelected: isSelected
                )
            } else {
                StaticCompact(
                    machine: machine,
                    liveEnabled: liveEnabled,
                    redacted: redacted,
                    isHovered: isHovered,
                    isSelected: isSelected
                )
            }
        }
        .frame(maxWidth: .infinity, minHeight: 98, maxHeight: .infinity, alignment: .topLeading)
        .background(RXCardBackground(radius: 12))
        .overlay {
            if isDropTarget {
                cardShape.strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
            } else if isSelected {
                cardShape.strokeBorder(Color.accentColor.opacity(0.75), lineWidth: 1.5)
            } else if isHovered {
                cardShape.strokeBorder(Color.primary.opacity(0.16), lineWidth: 0.75)
            }
        }
        .offset(y: isHovered ? -1 : 0)
        .contentShape(cardShape)
        .modifier(HomeCardHover(isHovered: $isHovered))
        .refreshVisibleServerStatus(machine.id)
        .onTapGesture(perform: onSelect)
        .contextMenu {
            ServerContextMenu(machine: machine.id)
            Divider()
            Button { onMoveToTop() } label: {
                Label(String(localized: "Move to Top"), systemImage: "arrow.up.to.line")
            }
            Button { onMoveToBottom() } label: {
                Label(String(localized: "Move to Bottom"), systemImage: "arrow.down.to.line")
            }
        }
    }

    private struct CompactHeader: View {
        let machine: RDMachine
        let redacted: RDMachine.RedactedLevel
        let isHovered: Bool
        let isSelected: Bool
        @Environment(\.serverActions) private var actions

        var body: some View {
            HStack(spacing: 6) {
                if let flag = machine.countryFlag {
                    Text(flag).font(.caption).fixedSize()
                }
                Text(redacted == .all ? "••••••" : machine.name)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.rxInk)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                HStack(spacing: 3) {
                    homeQuickIconButton("terminal", size: 22, help: "Open Terminal") { actions.openTerminal(machine.id) }
                    homeQuickIconButton("waveform.path.ecg", size: 22, help: "Open Monitor") { actions.openMonitor(machine.id) }
                }
                .opacity(isHovered || isSelected ? 1 : 0.45)
            }
            .padding(.horizontal, 10)
            .padding(.top, 9)
            .padding(.bottom, 7)
        }
    }

    private struct ObservedCompact: View {
        let machine: RDMachine
        @ObservedObject var session: MonitorSession
        let redacted: RDMachine.RedactedLevel
        let isHovered: Bool
        let isSelected: Bool

        var body: some View {
            HStack(spacing: 0) {
                MacCardHealthRail(color: MacCardHealthRail.color(for: session))
                    .padding(.vertical, 10)
                    .padding(.leading, 6)

                VStack(alignment: .leading, spacing: 0) {
                    CompactHeader(machine: machine, redacted: redacted, isHovered: isHovered, isSelected: isSelected)
                    CompactLiveStrip(reading: HomeCardReading(session), machine: machine)
                }
            }
        }
    }

    private struct StaticCompact: View {
        let machine: RDMachine
        let liveEnabled: Bool
        let redacted: RDMachine.RedactedLevel
        let isHovered: Bool
        let isSelected: Bool
        @Environment(\.serverActions) private var actions

        var body: some View {
            HStack(spacing: 0) {
                MacCardHealthRail(color: Color.secondary.opacity(0.30))
                    .padding(.vertical, 10)
                    .padding(.leading, 6)

                VStack(alignment: .leading, spacing: 0) {
                    CompactHeader(machine: machine, redacted: redacted, isHovered: isHovered, isSelected: isSelected)
                    VStack(spacing: 0) {
                        Spacer(minLength: 0)
                        HStack(spacing: 5) {
                            Image(systemName: liveEnabled ? "key" : "waveform.path.ecg")
                                .font(.system(size: 10))
                                .foregroundStyle(.rxInkTertiary)
                            Text(liveEnabled ? String(localized: "No credentials") : String(localized: "Live status paused"))
                                .font(.caption2)
                                .foregroundStyle(.rxInkTertiary)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 10)
                        Spacer(minLength: 0)
                        Divider().opacity(0.35).padding(.horizontal, 10)
                        HStack {
                            Text(redacted != .none ? "••••••" : machine.remoteAddress)
                                .font(.system(size: 9.5, design: .monospaced))
                                .foregroundStyle(.rxInkTertiary)
                            Spacer(minLength: 4)
                            if liveEnabled {
                                Button(String(localized: "Edit")) { actions.edit(machine.id) }
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(Color.accentColor)
                                    .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                }
            }
        }
    }

    private struct CompactLiveStrip: View {
        let reading: HomeCardReading
        let machine: RDMachine
        @Environment(\.serverActions) private var actions

        var body: some View {
            if reading.phase == .connected, reading.status.hasData {
                let status = reading.status
                let cpu = Double(status.processor.summary.sumUsed)
                let mem = status.memoryUsedPercent
                let disk = status.primaryDiskUsedPercent
                let down = Double(status.physicalReceivePerSecond)
                let up = Double(status.physicalTransmitPerSecond)
                let load1 = Double(status.system.load1)
                let loadRatio = load1 / Double(max(1, status.cores))
                let loadTint: Color = loadRatio >= 1.0 ? .red : (loadRatio >= 0.75 ? .orange : .rxInkSecondary)

                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 8) {
                        miniBar("CPU", cpu, base: .rxAccent)
                        miniBar("MEM", mem, base: .rxSeries2)
                        miniBar("DSK", disk, base: .purple)
                    }
                    .padding(.horizontal, 10)
                    .padding(.bottom, 7)

                    Spacer(minLength: 0)

                    Divider().opacity(0.35).padding(.horizontal, 10)

                    HStack(spacing: 6) {
                        HStack(spacing: 5) {
                            HStack(spacing: 2) {
                                Image(systemName: "arrow.up")
                                    .font(.system(size: 8, weight: .bold))
                                    .foregroundStyle(up > 0 ? Color.rxSeries2 : Color.secondary.opacity(0.5))
                                Text("\(ShortBytes.string(up))/s")
                            }
                            HStack(spacing: 2) {
                                Image(systemName: "arrow.down")
                                    .font(.system(size: 8, weight: .bold))
                                    .foregroundStyle(down > 0 ? Color.rxAccent : Color.secondary.opacity(0.5))
                                Text("\(ShortBytes.string(down))/s")
                            }
                        }
                        .font(.system(size: 9.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(.rxInkSecondary)
                        .contentTransition(.numericText())

                        Spacer(minLength: 2)

                        Text(String(format: "%.2f", load1))
                            .font(.system(size: 9.5, weight: .semibold).monospacedDigit())
                            .foregroundStyle(loadTint)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(Color.rxSurfaceSunken.opacity(0.85), in: Capsule())
                    }
                    .padding(.horizontal, 10)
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
                            .font(.system(size: 10.5))
                            .foregroundStyle(.rxInkSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .padding(.horizontal, 10)

                    Spacer(minLength: 0)

                    Divider().opacity(0.35).padding(.horizontal, 10)

                    HStack {
                        Text("Offline")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.red)
                        Spacer()
                        Button(String(localized: "Edit")) {
                            actions.edit(machine.id)
                        }
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 8) {
                        ForEach(0 ..< 3, id: \.self) { _ in
                            Capsule()
                                .fill(Color.primary.opacity(0.08))
                                .frame(height: 4)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.top, 8)

                    Spacer(minLength: 0)

                    Divider().opacity(0.35).padding(.horizontal, 10)

                    HStack(spacing: 5) {
                        ProgressView().controlSize(.mini)
                        Text("Connecting…")
                            .font(.caption2)
                            .foregroundStyle(.rxInkSecondary)
                        Spacer()
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
        }

        private func miniBar(_ label: String, _ percent: Double, base: Color) -> some View {
            let p = max(0, min(1, percent / 100))
            let tint = rxUsageColor(percent, base: base)
            return VStack(alignment: .leading, spacing: 3.5) {
                HStack(spacing: 2) {
                    Text(label).font(.system(size: 9, weight: .semibold)).foregroundStyle(.rxInkTertiary)
                    Spacer(minLength: 1)
                    Text("\(Int(percent.rounded()))%")
                        .font(.system(size: 10, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.rxInk)
                        .contentTransition(.numericText())
                }
                UsageBar(fraction: p, color: tint, height: 4.5)
            }
            .frame(maxWidth: .infinity)
        }
    }
}

private struct MacCardHealthRail: View {
    let color: Color

    static func color(for session: MonitorSession) -> Color {
        let base: Color = switch session.phase {
        case .connected: session.status.hasData ? .rxSuccess : .orange
        case .connecting: .orange
        case .failed, .closed: .red
        }
        return base.opacity(0.85)
    }

    var body: some View {
        Capsule()
            .fill(color)
            .frame(width: 3)
    }
}

// MARK: - Unified Pro Table List Style

private struct MacServerListTableCard: View {
    let machines: [RDMachine]
    let allMachines: [RDMachine]
    @ObservedObject var live: LiveStatusCenter
    let redacted: RDMachine.RedactedLevel
    let selection: RDMachine.ID?
    @Binding var dropTargetID: RDMachine.ID?
    @Binding var draggingID: RDMachine.ID?
    let onSelect: (RDMachine.ID) -> Void
    let onMove: (RDMachine.ID, RDMachine.ID) -> Void
    let onMoveToTop: (RDMachine.ID) -> Void
    let onMoveToBottom: (RDMachine.ID) -> Void

    var body: some View {
        let headerBg = Color.rxSurfaceSunken.opacity(0.55)
        return VStack(spacing: 0) {
            // Crisp aligned column header strip
            HStack(spacing: 14) {
                Text(String(localized: "Server"))
                    .frame(minWidth: 190, maxWidth: 250, alignment: .leading)
                HStack(spacing: 14) {
                    Text(String(localized: "CPU"))
                        .frame(minWidth: 82, maxWidth: 120, alignment: .leading)
                    Text(String(localized: "Memory"))
                        .frame(minWidth: 82, maxWidth: 120, alignment: .leading)
                    Text(String(localized: "Disk"))
                        .frame(minWidth: 82, maxWidth: 120, alignment: .leading)
                    Text(String(localized: "Network"))
                        .frame(minWidth: 84, alignment: .trailing)
                    Text(String(localized: "Load"))
                        .frame(minWidth: 72, alignment: .trailing)
                }
                .frame(maxWidth: .infinity)
                Spacer()
                    .frame(width: 86)
            }
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(.rxInkTertiary)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(headerBg)

            Hairline()

            LazyVStack(spacing: 0) {
                ForEach(Array(machines.enumerated()), id: \.element.id) { index, machine in
                    let isDropTarget = dropTargetID == machine.id && draggingID != machine.id
                    MacServerListRowCard(
                        machine: machine,
                        session: live.session(for: machine.id),
                        liveEnabled: live.isEnabled,
                        redacted: redacted,
                        isSelected: selection == machine.id,
                        isDropTarget: isDropTarget,
                        onSelect: { onSelect(machine.id) },
                        onMoveToTop: { onMoveToTop(machine.id) },
                        onMoveToBottom: { onMoveToBottom(machine.id) }
                    )
                    .draggable(machine.id.uuidString) {
                        HStack(spacing: 6) {
                            if let flag = machine.countryFlag { Text(flag) }
                            Text(redacted == .all ? "••••••" : machine.name)
                                .font(.caption.weight(.semibold))
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.rxSurface, in: Capsule())
                        .overlay(Capsule().strokeBorder(Color.accentColor.opacity(0.5), lineWidth: 1))
                        .onAppear { draggingID = machine.id }
                    }
                    .dropDestination(for: String.self) { items, _ in
                        defer {
                            draggingID = nil
                            dropTargetID = nil
                        }
                        guard let raw = items.first,
                              let sourceID = UUID(uuidString: raw),
                              sourceID != machine.id
                        else { return false }
                        onMove(sourceID, machine.id)
                        return true
                    } isTargeted: { targeted in
                        if targeted {
                            dropTargetID = machine.id
                        } else if dropTargetID == machine.id {
                            dropTargetID = nil
                        }
                    }
                    if index < machines.count - 1 {
                        Hairline().padding(.horizontal, 14)
                    }
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .background(RXCardBackground(radius: 14))
    }
}

private struct MacServerListRowCard: View {
    let machine: RDMachine
    let session: MonitorSession?
    let liveEnabled: Bool
    let redacted: RDMachine.RedactedLevel
    let isSelected: Bool
    let isDropTarget: Bool
    let onSelect: () -> Void
    let onMoveToTop: () -> Void
    let onMoveToBottom: () -> Void

    @State private var isHovered = false

    var body: some View {
        let rowBg: Color = isDropTarget
            ? Color.accentColor.opacity(0.16)
            : (isSelected
                ? Color.accentColor.opacity(0.10)
                : (isHovered ? Color.rxRowHover.opacity(0.70) : Color.clear))

        Group {
            if let session {
                ObservedRow(
                    machine: machine,
                    session: session,
                    redacted: redacted,
                    isHovered: isHovered,
                    isSelected: isSelected
                )
            } else {
                StaticRow(
                    machine: machine,
                    liveEnabled: liveEnabled,
                    redacted: redacted,
                    isHovered: isHovered,
                    isSelected: isSelected
                )
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(minHeight: 56)
        .background(rowBg, in: Rectangle())
        .overlay(alignment: .top) {
            if isDropTarget {
                Rectangle().fill(Color.accentColor).frame(height: 2)
            }
        }
        .contentShape(Rectangle())
        .modifier(HomeCardHover(isHovered: $isHovered, duration: 0.12))
        .refreshVisibleServerStatus(machine.id)
        .onTapGesture(perform: onSelect)
        .contextMenu {
            ServerContextMenu(machine: machine.id)
            Divider()
            Button { onMoveToTop() } label: {
                Label(String(localized: "Move to Top"), systemImage: "arrow.up.to.line")
            }
            Button { onMoveToBottom() } label: {
                Label(String(localized: "Move to Bottom"), systemImage: "arrow.down.to.line")
            }
        }
    }

    private struct ObservedRow: View {
        let machine: RDMachine
        @ObservedObject var session: MonitorSession
        let redacted: RDMachine.RedactedLevel
        let isHovered: Bool
        let isSelected: Bool
        @Environment(\.serverActions) private var actions

        var body: some View {
            let reading = HomeCardReading(session)
            let visuals = MacCardHeaderVisuals.from(reading)
            HStack(alignment: .center, spacing: 14) {
                HStack(spacing: 8) {
                    MacCardHealthRail(color: MacCardHealthRail.color(for: session))
                        .frame(height: 28)
                    if let flag = machine.countryFlag {
                        Text(flag).font(.callout).fixedSize()
                    }
                    VStack(alignment: .leading, spacing: 1.5) {
                        Text(redacted == .all ? "••••••" : machine.name)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.rxInk)
                            .fixedSize(horizontal: false, vertical: true)
                        MacCardSubtitle(
                            machine: machine,
                            releaseName: visuals.releaseName,
                            uptimeSec: visuals.uptimeSec,
                            redacted: redacted
                        )
                    }
                }
                .frame(minWidth: 190, maxWidth: 250, alignment: .leading)

                ListLiveColumns(reading: reading, machine: machine)

                HStack(spacing: 4) {
                    homeQuickIconButton("terminal", help: "Open Terminal") { actions.openTerminal(machine.id) }
                    homeQuickIconButton("folder", help: "Open Files") { actions.openFiles(machine.id) }
                    homeQuickIconButton("waveform.path.ecg", help: "Open Monitor") { actions.openMonitor(machine.id) }
                }
                .opacity(isHovered || isSelected ? 1 : 0.72)
                .frame(width: 86, alignment: .trailing)
            }
        }
    }

    private struct StaticRow: View {
        let machine: RDMachine
        let liveEnabled: Bool
        let redacted: RDMachine.RedactedLevel
        let isHovered: Bool
        let isSelected: Bool
        @Environment(\.serverActions) private var actions

        var body: some View {
            HStack(alignment: .center, spacing: 14) {
                HStack(spacing: 8) {
                    MacCardHealthRail(color: Color.secondary.opacity(0.30))
                        .frame(height: 28)
                    if let flag = machine.countryFlag {
                        Text(flag).font(.callout).fixedSize()
                    }
                    VStack(alignment: .leading, spacing: 1.5) {
                        Text(redacted == .all ? "••••••" : machine.name)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.rxInk)
                            .fixedSize(horizontal: false, vertical: true)
                        MacCardSubtitle(
                            machine: machine,
                            releaseName: nil,
                            uptimeSec: 0,
                            redacted: redacted
                        )
                    }
                }
                .frame(minWidth: 190, maxWidth: 250, alignment: .leading)

                HStack(spacing: 6) {
                    Image(systemName: liveEnabled ? "key" : "waveform.path.ecg")
                        .font(.caption)
                        .foregroundStyle(.rxInkTertiary)
                    Text(liveEnabled ? "Add credentials to see live metrics" : "Live status paused")
                        .font(.caption)
                        .foregroundStyle(.rxInkSecondary)
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity)

                HStack(spacing: 4) {
                    homeQuickIconButton("terminal", help: "Open Terminal") { actions.openTerminal(machine.id) }
                    homeQuickIconButton("folder", help: "Open Files") { actions.openFiles(machine.id) }
                    homeQuickIconButton("waveform.path.ecg", help: "Open Monitor") { actions.openMonitor(machine.id) }
                }
                .opacity(isHovered || isSelected ? 1 : 0.72)
                .frame(width: 86, alignment: .trailing)
            }
        }
    }

    private struct ListLiveColumns: View {
        let reading: HomeCardReading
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
                let loadTint: Color = loadRatio >= 1.0 ? .red : (loadRatio >= 0.75 ? .orange : .rxInkSecondary)

                HStack(spacing: 14) {
                    listMetric(cpu, base: .rxAccent, sub: "\(status.cores)c")
                    listMetric(mem, base: .rxSeries2, sub: status.memory.memTotal > 0 ? ShortBytes.string(status.memoryUsedKB * 1000) : nil)
                    listMetric(disk, base: .purple, sub: nil)

                    VStack(alignment: .trailing, spacing: 2) {
                        HStack(spacing: 2.5) {
                            Image(systemName: "arrow.up")
                                .font(.system(size: 8.5, weight: .bold))
                                .foregroundStyle(up > 0 ? Color.rxSeries2 : Color.secondary.opacity(0.45))
                            Text("\(ShortBytes.string(up))/s")
                        }
                        .foregroundStyle(up > 0 ? .rxInk : .rxInkSecondary)
                        HStack(spacing: 2.5) {
                            Image(systemName: "arrow.down")
                                .font(.system(size: 8.5, weight: .bold))
                                .foregroundStyle(down > 0 ? Color.rxAccent : Color.secondary.opacity(0.45))
                            Text("\(ShortBytes.string(down))/s")
                        }
                        .foregroundStyle(down > 0 ? .rxInk : .rxInkSecondary)
                    }
                    .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                    .contentTransition(.numericText())
                    .frame(minWidth: 84, alignment: .trailing)

                    Text(String(format: "%.2f · %.2f", load1, Double(status.system.load5)))
                        .font(.caption2.weight(.semibold).monospacedDigit())
                        .foregroundStyle(loadTint)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(
                            loadRatio >= 0.75 ? loadTint.opacity(0.12) : Color.rxSurfaceSunken.opacity(0.75),
                            in: Capsule()
                        )
                        .frame(minWidth: 72, alignment: .trailing)
                }
                .frame(maxWidth: .infinity)
            } else if case let .failed(reason) = reading.phase {
                HStack(spacing: 8) {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.caption2)
                            .foregroundStyle(.red)
                        Text(reason)
                            .font(.caption)
                            .foregroundStyle(.rxInkSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Color.red.opacity(0.08), in: Capsule())

                    Spacer(minLength: 4)

                    Button(String(localized: "Edit Server")) {
                        actions.edit(machine.id)
                    }
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
                    .buttonStyle(.plain)
                }
                .frame(maxWidth: .infinity)
            } else {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text("Connecting…")
                        .font(.caption)
                        .foregroundStyle(.rxInkSecondary)
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity)
            }
        }

        private func listMetric(_ percent: Double, base: Color, sub: String?) -> some View {
            let p = max(0, min(1, percent / 100))
            return VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 3) {
                    Text("\(Int(percent.rounded()))%")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.rxInk)
                        .contentTransition(.numericText())
                    Spacer(minLength: 2)
                    if let sub {
                        Text(sub)
                            .font(.system(size: 9.5).monospacedDigit())
                            .foregroundStyle(.rxInkTertiary)
                    }
                }
                UsageBar(fraction: p, color: rxUsageColor(percent, base: base), height: 4.5)
            }
            .frame(minWidth: 82, maxWidth: 120)
        }
    }
}

private func homeQuickIconButton(_ systemImage: String, size: CGFloat = 26, help: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
        Image(systemName: systemImage)
            .font(.system(size: size >= 26 ? 11.5 : 10, weight: .semibold))
            .foregroundStyle(Color.accentColor)
            .frame(width: size, height: size)
            .background(Color.accentColor.opacity(0.11), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    }
    .buttonStyle(.plain)
    .help(help)
}
