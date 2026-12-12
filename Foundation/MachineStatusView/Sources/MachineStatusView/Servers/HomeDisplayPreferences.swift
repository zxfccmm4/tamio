//
//  HomeDisplayPreferences.swift
//  MachineStatusView
//
//  Shared Home sorting, custom drag order, offline-server filtering, and
//  coalesced session observation used by both macOS and iOS Home views.
//

import Combine
import Foundation
import MachineStatus
import TamioModule

/// How servers are ordered on the Home dashboard.
public enum HomeSortOrder: String, CaseIterable, Identifiable, Sendable {
    case custom
    case status
    case name
    case cpu
    case memory
    case load

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .custom: String(localized: "Custom Order")
        case .status: String(localized: "Online First")
        case .name: String(localized: "Name (A–Z)")
        case .cpu: String(localized: "CPU Usage")
        case .memory: String(localized: "Memory Usage")
        case .load: String(localized: "System Load")
        }
    }

    public var shortTitle: String {
        switch self {
        case .custom: String(localized: "Custom")
        case .status: String(localized: "Status")
        case .name: String(localized: "Name")
        case .cpu: String(localized: "CPU")
        case .memory: String(localized: "Memory")
        case .load: String(localized: "Load")
        }
    }

    public var systemImage: String {
        switch self {
        case .custom: "line.3.horizontal"
        case .status: "circle.inset.filled"
        case .name: "textformat"
        case .cpu: "cpu"
        case .memory: "memorychip"
        case .load: "gauge.medium"
        }
    }

    /// True when ordering depends on live numeric metrics (throttled updates).
    public var tracksLiveMetrics: Bool {
        switch self {
        case .cpu, .memory, .load: true
        case .custom, .status, .name: false
        }
    }

    /// True when ordering depends on connection phase transitions.
    public var tracksSessionPhase: Bool {
        switch self {
        case .status, .cpu, .memory, .load: true
        case .custom, .name: false
        }
    }
}

/// Persisted Home display preferences shared between macOS and iOS.
@MainActor
public final class HomeDisplayStore: ObservableObject {
    public static let shared = HomeDisplayStore()

    private static let sortOrderKey = "sb.moe.tamio.home.sortOrder"
    private static let hideOfflineKey = "sb.moe.tamio.home.hideOffline"
    private static let customOrderKey = "sb.moe.tamio.home.customOrder"

    private let defaults: UserDefaults

    @Published public var sortOrder: HomeSortOrder {
        didSet {
            guard sortOrder != oldValue else { return }
            defaults.set(sortOrder.rawValue, forKey: Self.sortOrderKey)
        }
    }

    @Published public var hideOffline: Bool {
        didSet {
            guard hideOffline != oldValue else { return }
            defaults.set(hideOffline, forKey: Self.hideOfflineKey)
        }
    }

    @Published public private(set) var customOrder: [RDMachine.ID] {
        didSet {
            guard customOrder != oldValue else { return }
            defaults.set(customOrder.map(\.uuidString), forKey: Self.customOrderKey)
        }
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let rawSort = defaults.string(forKey: Self.sortOrderKey) ?? ""
        sortOrder = HomeSortOrder(rawValue: rawSort) ?? .custom
        hideOffline = defaults.bool(forKey: Self.hideOfflineKey)
        let rawIDs = defaults.stringArray(forKey: Self.customOrderKey) ?? []
        customOrder = rawIDs.compactMap(UUID.init(uuidString:))
    }

    /// A server is considered offline only when live monitoring is active and its
    /// session has explicitly failed or closed. Connecting and unmonitored hosts
    /// stay visible so freshly launched views never hide the fleet.
    public static func isOffline(session: MonitorSession?, liveEnabled: Bool) -> Bool {
        guard liveEnabled, let session else { return false }
        switch session.phase {
        case .failed, .closed:
            return true
        case .connecting, .connected:
            return false
        }
    }

    /// Filters and sorts `machines` according to current preferences.
    public func arrange(
        _ machines: [RDMachine],
        sessionLookup: (RDMachine.ID) -> MonitorSession?,
        liveEnabled: Bool
    ) -> (visible: [RDMachine], hiddenOfflineCount: Int) {
        var hiddenOfflineCount = 0
        let filtered: [RDMachine]
        if hideOffline, liveEnabled {
            var kept: [RDMachine] = []
            kept.reserveCapacity(machines.count)
            for machine in machines {
                if Self.isOffline(session: sessionLookup(machine.id), liveEnabled: liveEnabled) {
                    hiddenOfflineCount += 1
                } else {
                    kept.append(machine)
                }
            }
            filtered = kept
        } else {
            filtered = machines
        }

        let orderIndex = Dictionary(uniqueKeysWithValues: customOrder.enumerated().map { ($1, $0) })
        let fallbackIndex = Dictionary(uniqueKeysWithValues: filtered.enumerated().map { ($1.id, $0) })

        func customTieBreak(_ lhs: RDMachine, _ rhs: RDMachine) -> Bool {
            let lIdx = orderIndex[lhs.id]
            let rIdx = orderIndex[rhs.id]
            switch (lIdx, rIdx) {
            case let (l?, r?): return l < r
            case (_?, nil): return true
            case (nil, _?): return false
            case (nil, nil):
                return (fallbackIndex[lhs.id] ?? 0) < (fallbackIndex[rhs.id] ?? 0)
            }
        }

        let sorted: [RDMachine] = switch sortOrder {
        case .custom:
            filtered.sorted(by: customTieBreak)
        case .name:
            filtered.sorted { lhs, rhs in
                let cmp = lhs.name.localizedStandardCompare(rhs.name)
                if cmp != .orderedSame { return cmp == .orderedAscending }
                return customTieBreak(lhs, rhs)
            }
        case .status:
            filtered.sorted { lhs, rhs in
                let lRank = statusRank(for: sessionLookup(lhs.id))
                let rRank = statusRank(for: sessionLookup(rhs.id))
                if lRank != rRank { return lRank < rRank }
                return customTieBreak(lhs, rhs)
            }
        case .cpu:
            filtered.sorted { lhs, rhs in
                let lVal = metricValue(for: sessionLookup(lhs.id)) { Double($0.processor.summary.sumUsed) }
                let rVal = metricValue(for: sessionLookup(rhs.id)) { Double($0.processor.summary.sumUsed) }
                if lVal != rVal { return lVal > rVal }
                return customTieBreak(lhs, rhs)
            }
        case .memory:
            filtered.sorted { lhs, rhs in
                let lVal = metricValue(for: sessionLookup(lhs.id)) { $0.memoryUsedPercent }
                let rVal = metricValue(for: sessionLookup(rhs.id)) { $0.memoryUsedPercent }
                if lVal != rVal { return lVal > rVal }
                return customTieBreak(lhs, rhs)
            }
        case .load:
            filtered.sorted { lhs, rhs in
                let lVal = metricValue(for: sessionLookup(lhs.id)) { Double($0.system.load1) }
                let rVal = metricValue(for: sessionLookup(rhs.id)) { Double($0.system.load1) }
                if lVal != rVal { return lVal > rVal }
                return customTieBreak(lhs, rhs)
            }
        }

        return (sorted, hiddenOfflineCount)
    }

    /// Moves `sourceID` to the position of `targetID` and switches to `.custom` sort.
    public func move(
        sourceID: RDMachine.ID,
        to targetID: RDMachine.ID,
        visibleMachines: [RDMachine],
        allMachines: [RDMachine]
    ) {
        guard sourceID != targetID else { return }
        var orderedIDs = baselineOrder(visibleMachines: visibleMachines, allMachines: allMachines)
        guard let fromIndex = orderedIDs.firstIndex(of: sourceID),
              let toIndex = orderedIDs.firstIndex(of: targetID)
        else { return }

        let moved = orderedIDs.remove(at: fromIndex)
        orderedIDs.insert(moved, at: toIndex)
        customOrder = orderedIDs
        if sortOrder != .custom {
            sortOrder = .custom
        }
    }

    /// Reorders `visibleMachines` using SwiftUI `List.onMove` offsets and switches to `.custom`.
    public func moveVisible(
        fromOffsets source: IndexSet,
        toOffset destination: Int,
        visibleMachines: [RDMachine],
        allMachines: [RDMachine]
    ) {
        var visibleIDs = visibleMachines.map(\.id)
        let moving = source.sorted().map { visibleIDs[$0] }
        for index in source.sorted(by: >) {
            visibleIDs.remove(at: index)
        }
        let adjustedDest = destination - source.filter { $0 < destination }.count
        let insertAt = max(0, min(adjustedDest, visibleIDs.count))
        visibleIDs.insert(contentsOf: moving, at: insertAt)

        // Merge reordered visible slice back into the full machine order.
        let fullBaseline = baselineOrder(visibleMachines: visibleMachines, allMachines: allMachines)
        let visibleSet = Set(visibleIDs)
        var visibleIter = visibleIDs.makeIterator()
        var merged: [RDMachine.ID] = []
        merged.reserveCapacity(fullBaseline.count)
        for id in fullBaseline {
            if visibleSet.contains(id) {
                if let next = visibleIter.next() {
                    merged.append(next)
                }
            } else {
                merged.append(id)
            }
        }
        customOrder = merged
        if sortOrder != .custom {
            sortOrder = .custom
        }
    }

    /// Moves a server to the top of the custom order.
    public func moveToTop(_ id: RDMachine.ID, visibleMachines: [RDMachine], allMachines: [RDMachine]) {
        var orderedIDs = baselineOrder(visibleMachines: visibleMachines, allMachines: allMachines)
        guard let index = orderedIDs.firstIndex(of: id), index > 0 else {
            if sortOrder != .custom { sortOrder = .custom }
            return
        }
        orderedIDs.remove(at: index)
        orderedIDs.insert(id, at: 0)
        customOrder = orderedIDs
        if sortOrder != .custom {
            sortOrder = .custom
        }
    }

    /// Moves a server to the bottom of the custom order.
    public func moveToBottom(_ id: RDMachine.ID, visibleMachines: [RDMachine], allMachines: [RDMachine]) {
        var orderedIDs = baselineOrder(visibleMachines: visibleMachines, allMachines: allMachines)
        guard let index = orderedIDs.firstIndex(of: id), index < orderedIDs.count - 1 else {
            if sortOrder != .custom { sortOrder = .custom }
            return
        }
        orderedIDs.remove(at: index)
        orderedIDs.append(id)
        customOrder = orderedIDs
        if sortOrder != .custom {
            sortOrder = .custom
        }
    }

    /// Resets the custom order to alphabetical order.
    public func resetCustomOrder(allMachines: [RDMachine]) {
        customOrder = allMachines
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            .map(\.id)
    }

    private func baselineOrder(visibleMachines: [RDMachine], allMachines: [RDMachine]) -> [RDMachine.ID] {
        let allIDs = Set(allMachines.map(\.id))
        var result: [RDMachine.ID] = []
        var seen = Set<RDMachine.ID>()

        if sortOrder != .custom {
            // Snapshot current visible arrangement first so dragging from a preset sort feels natural.
            for machine in visibleMachines where seen.insert(machine.id).inserted {
                result.append(machine.id)
            }
        }

        for id in customOrder where allIDs.contains(id) && seen.insert(id).inserted {
            result.append(id)
        }
        for machine in allMachines where seen.insert(machine.id).inserted {
            result.append(machine.id)
        }
        return result
    }

    private func statusRank(for session: MonitorSession?) -> Int {
        guard let session else { return 2 }
        switch session.phase {
        case .connected:
            return session.status.hasData ? 0 : 1
        case .connecting:
            return 1
        case .failed, .closed:
            return 3
        }
    }

    private func metricValue(for session: MonitorSession?, extract: (ServerStatus) -> Double) -> Double {
        guard let session, session.phase == .connected, session.status.hasData else {
            return -1
        }
        return extract(session.status)
    }
}

/// Coalesced session observer that only subscribes when Home actually needs
/// phase changes (hide-offline / status sort) or live metrics (CPU/Mem/Load sort).
/// In default custom/name order without hide-offline, it keeps zero subscriptions.
@MainActor
public final class HomeLiveOrderWatcher: ObservableObject {
    @Published public private(set) var revision = 0

    private var boundSignature: (ids: Set<MonitorSession.ID>, phase: Bool, metrics: Bool, active: Bool)?
    private var cancellables = Set<AnyCancellable>()
    private let trigger = PassthroughSubject<Void, Never>()
    private var triggerCancellable: AnyCancellable?

    public init() {}

    public func bind(sessions: [MonitorSession], needsPhase: Bool, needsMetrics: Bool, active: Bool = true) {
        let idSet = Set(sessions.map(\.id))
        let previous = boundSignature
        if let prev = previous,
           prev.ids == idSet,
           prev.phase == needsPhase,
           prev.metrics == needsMetrics,
           prev.active == active
        {
            return
        }
        boundSignature = (idSet, needsPhase, needsMetrics, active)
        cancellables.removeAll()
        triggerCancellable?.cancel()
        triggerCancellable = nil

        guard active, needsPhase || needsMetrics, !sessions.isEmpty else { return }

        if let previous, !previous.active {
            // Re-apply sort/filter once on resume to catch updates missed while paused.
            revision &+= 1
        }

        if needsMetrics {
            triggerCancellable = trigger
                .throttle(for: .seconds(5.0), scheduler: RunLoop.main, latest: true)
                .sink { [weak self] in self?.revision &+= 1 }
        } else {
            triggerCancellable = trigger
                .debounce(for: .milliseconds(250), scheduler: RunLoop.main)
                .sink { [weak self] in self?.revision &+= 1 }
        }

        for session in sessions {
            if needsPhase || needsMetrics {
                session.$phase
                    .dropFirst()
                    .sink { [weak self] _ in self?.trigger.send(()) }
                    .store(in: &cancellables)
            }
            if needsMetrics {
                session.$lastUpdate
                    .dropFirst()
                    .sink { [weak self] _ in self?.trigger.send(()) }
                    .store(in: &cancellables)
            }
        }
    }
}
