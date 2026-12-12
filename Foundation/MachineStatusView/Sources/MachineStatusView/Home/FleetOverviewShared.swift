//
//  FleetOverviewShared.swift
//  MachineStatusView
//
//  Unified cross-platform fleet telemetry aggregator, region summary catalog,
//  and SSH flight geo-endpoint resolver shared by macOS and iOS.
//

import CoreLocation
import Foundation
import MachineStatus
import TamioModule

// MARK: - Region Detection & Geo Coordinates

public struct FleetRegionSummary: Identifiable, Equatable, Sendable {
    public let code: String
    public let displayName: String
    public let flag: String
    public let latitude: Double
    public let longitude: Double
    public let onlineCount: Int
    public let totalCount: Int

    public init(
        code: String,
        displayName: String,
        flag: String,
        latitude: Double,
        longitude: Double,
        onlineCount: Int,
        totalCount: Int
    ) {
        self.code = code
        self.displayName = displayName
        self.flag = flag
        self.latitude = latitude
        self.longitude = longitude
        self.onlineCount = onlineCount
        self.totalCount = totalCount
    }

    public var id: String { code }
    public var hasOnline: Bool { onlineCount > 0 }

    public var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }
}

public enum FleetRegionCatalog {
    public static func localizedName(for code: String) -> String {
        if let name = Locale.current.localizedString(forRegionCode: code), !name.isEmpty {
            return name
        }
        return code
    }

    public static func flag(for code: String) -> String {
        RDMachine.flag(for: code) ?? "🌐"
    }

    public static func detectRegionCode(for machine: RDMachine) -> String? {
        machine.detectedRegionCode
    }

    public static func detectRegionCode(in raw: String) -> String? {
        RDMachine.regionCode(in: raw)
    }

    public static func coordinates(for code: String) -> (lat: Double, lon: Double) {
        if let coord = GeoCatalog.coordinates(forCountry: code) {
            return (coord.latitude, coord.longitude)
        }
        let origin = GeoCatalog.currentLocalOrigin()
        return (origin.latitude, origin.longitude)
    }
}

// MARK: - Geo Endpoint & Local Origin Resolver

public struct SSHGeoEndpoint: Equatable, Sendable {
    public let label: String
    public let subtitle: String
    public let flag: String?
    public let latitude: Double
    public let longitude: Double
    public let isLocal: Bool

    public init(
        label: String,
        subtitle: String,
        flag: String?,
        latitude: Double,
        longitude: Double,
        isLocal: Bool = false
    ) {
        self.label = label
        self.subtitle = subtitle
        self.flag = flag
        self.latitude = latitude
        self.longitude = longitude
        self.isLocal = isLocal
    }

    public var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }
}

public enum LocalGeoResolver {
    public static func currentOrigin() -> SSHGeoEndpoint {
        let local = GeoCatalog.currentLocalOrigin()
        let subtitle = local.city
            ?? (local.regionCode.isEmpty ? String(localized: "Local") : GeoCatalog.localizedCountryName(for: local.regionCode))
        return SSHGeoEndpoint(
            label: String(localized: "My Location"),
            subtitle: subtitle,
            flag: local.regionCode.isEmpty ? nil : RDMachine.flag(for: local.regionCode),
            latitude: local.latitude,
            longitude: local.longitude
        )
    }

    public static func destination(for machine: RDMachine, origin: SSHGeoEndpoint) -> SSHGeoEndpoint {
        // Pure local/LAN servers stay inside the user's own metro area rather than jumping across seas.
        if machine.explicitOrInferredRegionCode == nil, machine.isLocalOrPrivateAddress {
            let destLat = max(-70.0, min(72.0, origin.latitude + 0.18))
            let destLon = wrapLongitude(origin.longitude + 0.24)
            return SSHGeoEndpoint(
                label: machine.name,
                subtitle: String(localized: "Local Network"),
                flag: machine.countryFlag ?? origin.flag,
                latitude: destLat,
                longitude: destLon,
                isLocal: true
            )
        }

        if let location = GeoCatalog.location(for: machine) {
            var lat = location.latitude
            var lon = location.longitude
            let rawDist = distanceKilometers(
                from: origin.coordinate,
                to: CLLocationCoordinate2D(latitude: lat, longitude: lon)
            )
            if rawDist < 60 {
                lat = max(-70.0, min(72.0, lat + 0.25))
                lon = wrapLongitude(lon + 0.34)
            }
            let countryName = FleetRegionCatalog.localizedName(for: location.regionCode)
            let subtitle = location.city ?? countryName
            return SSHGeoEndpoint(
                label: machine.name,
                subtitle: subtitle,
                flag: FleetRegionCatalog.flag(for: location.regionCode),
                latitude: lat,
                longitude: lon,
                isLocal: false
            )
        }

        let destLat = max(-70.0, min(72.0, origin.latitude + 0.35))
        let destLon = wrapLongitude(origin.longitude + 0.48)
        return SSHGeoEndpoint(
            label: machine.name,
            subtitle: machine.remoteAddress,
            flag: machine.countryFlag,
            latitude: destLat,
            longitude: destLon,
            isLocal: false
        )
    }

    public static func distanceKilometers(from a: CLLocationCoordinate2D, to b: CLLocationCoordinate2D) -> Double {
        CLLocation(latitude: a.latitude, longitude: a.longitude)
            .distance(from: CLLocation(latitude: b.latitude, longitude: b.longitude)) / 1000.0
    }

    private static func wrapLongitude(_ lon: Double) -> Double {
        var wrapped = lon
        if wrapped > 180 { wrapped -= 360 }
        if wrapped < -180 { wrapped += 360 }
        return wrapped
    }
}

// MARK: - Fleet Overview Telemetry Aggregator

@MainActor
public final class HomeFleetOverviewModel: ObservableObject {
    public struct Snapshot: Identifiable, Equatable {
        public struct NodeTraffic: Identifiable, Equatable {
            public let id: String
            public let name: String
            public let upload: Double
            public let download: Double
            public var total: Double { upload + download }

            public init(id: String, name: String, upload: Double, download: Double) {
                self.id = id
                self.name = name
                self.upload = upload
                self.download = download
            }
        }

        public let id: Int
        public let timestamp: Date
        public let onlineCount: Int
        public let totalCount: Int
        public let totalCores: Int
        public let avgCPU: Double
        public let memoryUsedBytes: Double
        public let memoryTotalBytes: Double
        public let uploadBytesPerSec: Double
        public let downloadBytesPerSec: Double
        public let topNodes: [NodeTraffic]

        public var memoryPercent: Double {
            guard memoryTotalBytes > 0 else { return 0 }
            return min(100, max(0, memoryUsedBytes / memoryTotalBytes * 100))
        }
    }

    public enum TimeWindow: Int, CaseIterable, Identifiable {
        case seconds60 = 60
        case seconds180 = 180
        case seconds300 = 300

        public var id: Int { rawValue }

        public var title: String {
            switch self {
            case .seconds60: String(localized: "Last 60s")
            case .seconds180: String(localized: "Last 3 min")
            case .seconds300: String(localized: "Last 5 min")
            }
        }
    }

    @Published public private(set) var snapshots: [Snapshot] = []
    @Published public private(set) var lastHeartbeatAt: Date?
    @Published public private(set) var regions: [FleetRegionSummary] = []

    private var boundMachineIDSet: Set<RDMachine.ID> = []
    private var boundSessionIDSet: Set<MonitorSession.ID> = []
    private var boundMachines: [RDMachine] = []
    private var boundSessions: [RDMachine.ID: MonitorSession] = [:]
    private var nextID = 1
    private var lastSampledAt: Date = .distantPast
    private static let sampleInterval = 5.0
    private static let maxStoredSnapshots = 61

    public init() {}

    public func bind(machines: [RDMachine], sessions: [MonitorSession]) {
        let machineIDs = Set(machines.map(\.id))
        let sessionIDs = Set(sessions.map(\.id))
        let membershipChanged = machineIDs != boundMachineIDSet
        let sessionsChanged = sessionIDs != boundSessionIDSet

        boundMachines = machines
        boundSessions = Dictionary(uniqueKeysWithValues: sessions.map { ($0.machine.id, $0) })

        if membershipChanged {
            let hadPreviousFleet = !boundMachineIDSet.isEmpty
            boundMachineIDSet = machineIDs
            boundSessionIDSet = sessionIDs
            if hadPreviousFleet {
                snapshots = []
                lastHeartbeatAt = nil
            }
            if snapshots.isEmpty {
                seedFromSessionHistories()
            }
            sampleNow()
        } else if sessionsChanged {
            boundSessionIDSet = sessionIDs
            if snapshots.isEmpty {
                seedFromSessionHistories()
            }
            sampleNow()
        } else {
            recomputeRegions()
        }
    }

    /// Samples the cached fleet on a fixed cadence only while visible on screen.
    public func sampleWhileVisible() async {
        while !Task.isCancelled {
            if snapshots.isEmpty {
                seedFromSessionHistories()
            }
            let remaining = Self.sampleInterval - Date().timeIntervalSince(lastSampledAt)
            if remaining > 0 {
                try? await Task.sleep(for: .seconds(remaining))
                continue
            }
            sampleNow()
        }
    }

    public func snapshots(in window: TimeWindow) -> [Snapshot] {
        guard let latest = snapshots.last?.timestamp else { return [] }
        let cutoff = latest.addingTimeInterval(-Double(window.rawValue))
        let filtered = snapshots.filter { $0.timestamp >= cutoff }
        return filtered.isEmpty ? Array(snapshots.suffix(2)) : filtered
    }

    private func seedFromSessionHistories() {
        let connected = boundSessions.values.filter { $0.phase == .connected && !$0.history.cpu.isEmpty }
        guard !connected.isEmpty else { return }
        let maxCount = connected.map(\.history.cpu.count).max() ?? 0
        guard maxCount >= 2 else { return }

        let now = Date()
        let interval = Double(max(3, TamioStore.shared.monitorInterval))
        let count = min(maxCount, 24)
        let totalCores = connected.reduce(0) { $0 + $1.status.cores }
        let memTotal = connected.reduce(0.0) { $0 + Double($1.status.memory.memTotal) * 1024.0 }
        var seeded: [Snapshot] = []
        seeded.reserveCapacity(count)

        for offset in 0 ..< count {
            let fromEnd = count - 1 - offset
            var cpuSum = 0.0
            var cpuCount = 0
            var memPctSum = 0.0
            var memCount = 0
            var upSum = 0.0
            var downSum = 0.0

            for session in connected {
                let h = session.history
                let idx = h.cpu.count - 1 - fromEnd
                guard idx >= 0 else { continue }
                cpuSum += h.cpu[idx]
                cpuCount += 1
                if idx < h.memory.count {
                    memPctSum += h.memory[idx]
                    memCount += 1
                }
                if idx < h.physicalTransmit.count { upSum += h.physicalTransmit[idx] }
                if idx < h.physicalReceive.count { downSum += h.physicalReceive[idx] }
            }

            let avgMemPct = memCount > 0 ? memPctSum / Double(memCount) : 0
            let ts = now.addingTimeInterval(-Double(fromEnd) * interval)

            seeded.append(Snapshot(
                id: allocateID(),
                timestamp: ts,
                onlineCount: connected.count,
                totalCount: boundMachines.count,
                totalCores: totalCores,
                avgCPU: cpuCount > 0 ? cpuSum / Double(cpuCount) : 0,
                memoryUsedBytes: memTotal * (avgMemPct / 100.0),
                memoryTotalBytes: memTotal,
                uploadBytesPerSec: upSum,
                downloadBytesPerSec: downSum,
                topNodes: []
            ))
        }
        snapshots = seeded
        lastHeartbeatAt = connected.compactMap(\.lastUpdate).max()
    }

    private func sampleNow() {
        let now = Date()
        lastSampledAt = now

        var online = 0
        var totalCores = 0
        var cpuSum = 0.0
        var memUsed = 0.0
        var memTotal = 0.0
        var upSum = 0.0
        var downSum = 0.0
        var latestUpdate: Date?
        var contributors: [Snapshot.NodeTraffic] = []

        for machine in boundMachines {
            guard let session = boundSessions[machine.id],
                  session.phase == .connected,
                  session.status.hasData
            else { continue }

            online += 1
            let status = session.status
            totalCores += status.cores
            cpuSum += Double(status.processor.summary.sumUsed)
            memUsed += status.memoryUsedKB * 1024.0
            memTotal += Double(status.memory.memTotal) * 1024.0

            let up = Double(status.physicalTransmitPerSecond)
            let down = Double(status.physicalReceivePerSecond)
            upSum += up
            downSum += down

            contributors.append(Snapshot.NodeTraffic(
                id: machine.id.uuidString,
                name: machine.name,
                upload: up,
                download: down
            ))

            if let updated = session.lastUpdate, latestUpdate == nil || updated > latestUpdate! {
                latestUpdate = updated
            }
        }

        let top = contributors.sorted { $0.total > $1.total }.prefix(4)
        let snap = Snapshot(
            id: allocateID(),
            timestamp: now,
            onlineCount: online,
            totalCount: boundMachines.count,
            totalCores: totalCores,
            avgCPU: online > 0 ? cpuSum / Double(online) : 0,
            memoryUsedBytes: memUsed,
            memoryTotalBytes: memTotal,
            uploadBytesPerSec: upSum,
            downloadBytesPerSec: downSum,
            topNodes: Array(top)
        )

        snapshots.append(snap)
        if snapshots.count > Self.maxStoredSnapshots {
            snapshots.removeFirst(snapshots.count - Self.maxStoredSnapshots)
        }
        if let latestUpdate, lastHeartbeatAt != latestUpdate {
            lastHeartbeatAt = latestUpdate
        }
        recomputeRegions()
    }

    private func recomputeRegions() {
        var counts: [String: (online: Int, total: Int, coords: [(lat: Double, lon: Double)])] = [:]
        for machine in boundMachines {
            guard let code = FleetRegionCatalog.detectRegionCode(for: machine) else { continue }
            var entry = counts[code] ?? (0, 0, [])
            entry.total += 1
            if let session = boundSessions[machine.id], session.phase == .connected, session.status.hasData {
                entry.online += 1
            }
            if let loc = GeoCatalog.location(for: machine) {
                entry.coords.append((loc.latitude, loc.longitude))
            }
            counts[code] = entry
        }

        let nextRegions = counts.compactMap { code, value -> FleetRegionSummary? in
            let coords: (lat: Double, lon: Double)
            if let centroid = EarthGeoMath.centroid(of: value.coords) {
                coords = centroid
            } else if let country = GeoCatalog.coordinates(forCountry: code) {
                coords = (country.latitude, country.longitude)
            } else {
                return nil
            }
            return FleetRegionSummary(
                code: code,
                displayName: FleetRegionCatalog.localizedName(for: code),
                flag: FleetRegionCatalog.flag(for: code),
                latitude: coords.lat,
                longitude: coords.lon,
                onlineCount: value.online,
                totalCount: value.total
            )
        }
        .sorted { lhs, rhs in
            if lhs.totalCount != rhs.totalCount { return lhs.totalCount > rhs.totalCount }
            if lhs.onlineCount != rhs.onlineCount { return lhs.onlineCount > rhs.onlineCount }
            return lhs.code < rhs.code
        }
        if nextRegions != regions {
            regions = nextRegions
        }
    }

    private func allocateID() -> Int {
        defer { nextID += 1 }
        return nextID
    }
}
