//
//  MachineGeoLocator.swift
//  TamioModule
//
//  Lightweight, non-blocking public-IP geolocation to automatically populate
//  country flags and map coordinates for servers whose name/hostname gives no
//  region clue. Strictly skips private/LAN/Tailscale/loopback addresses.
//

import Darwin
import Foundation

public actor MachineGeoLocator {
    public static let shared = MachineGeoLocator()

    private var cache: [String: GeoLocation?] = [:]
    private var inFlight: Set<String> = []
    private var backfilledMachineIDs: Set<UUID> = []

    /// Resolves `address` (IPv4, IPv6, or public hostname) to a `GeoLocation` (country code,
    /// city, latitude, longitude). Local/LAN/private addresses resolve immediately from the
    /// user's local device region without making any network requests.
    public func lookupGeo(for rawAddress: String) async -> GeoLocation? {
        let host = Self.cleanHost(rawAddress)
        guard !host.isEmpty else { return nil }
        if RDMachine.isLocalOrPrivateAddress(host) {
            return GeoCatalog.currentLocalOrigin()
        }

        if let cached = cache[host] {
            return cached
        }
        guard !inFlight.contains(host) else { return nil }
        inFlight.insert(host)
        defer { inFlight.remove(host) }

        guard let ip = await Self.resolvePublicIP(for: host) else {
            cache[host] = nil
            return nil
        }

        let location = await Self.queryGeoIP(ip: ip)
        cache[host] = location
        return location
    }

    /// Resolves `address` (IPv4, IPv6, or public hostname) to an ISO 3166-1 alpha-2 country code.
    /// Local/LAN/private addresses resolve to the user's current local region without network I/O.
    public func lookupRegionCode(for rawAddress: String) async -> String? {
        let host = Self.cleanHost(rawAddress)
        guard !host.isEmpty else { return nil }
        if RDMachine.isLocalOrPrivateAddress(host) {
            return GeoCatalog.localRegionCode()
        }
        return await lookupGeo(for: host)?.regionCode
    }

    /// Resolves and persists `regionCode` and GeoIP coordinates on a public-IP server if missing.
    /// Local/LAN/private servers are skipped because they derive their region live from the device.
    public func resolveAndPersistIfNeeded(machineID: RDMachine.ID, in store: TamioStore) async {
        let snapshot: (address: String, needsLookup: Bool) = await MainActor.run {
            guard let m = store.machineGroup.machines.first(where: { $0.id == machineID }),
                  !m.remoteAddress.isEmpty,
                  !m.isLocalOrPrivateAddress
            else {
                return ("", false)
            }
            let needsRegion = m.detectedRegionCode == nil
            let needsCoords = m.geoLocation == nil
            return (m.remoteAddress, needsRegion || needsCoords)
        }
        guard snapshot.needsLookup, !snapshot.address.isEmpty, let geo = await lookupGeo(for: snapshot.address) else { return }
        await MainActor.run {
            guard var current = store.machineGroup.machines.first(where: { $0.id == machineID }) else { return }
            let before = current
            if current.regionCode == nil {
                current.setGeoLocation(geo, updateRegionCode: current.explicitOrInferredRegionCode == nil)
            } else if current.regionCode == geo.regionCode {
                current.setGeoLocation(geo, updateRegionCode: false)
            }
            if current != before {
                store.machineGroup.insert(current)
            }
        }
    }

    /// One-time background backfill for existing public-IP servers missing a region or GeoIP coordinates.
    public func backfillMissingRegions(in store: TamioStore) async {
        let candidates: [(id: RDMachine.ID, address: String)] = await MainActor.run {
            store.machineGroup.machines
                .filter { !$0.remoteAddress.isEmpty && !$0.isLocalOrPrivateAddress && ($0.detectedRegionCode == nil || $0.geoLocation == nil) }
                .map { ($0.id, $0.remoteAddress) }
        }
        let pending = candidates.filter { !backfilledMachineIDs.contains($0.id) }
        guard !pending.isEmpty else { return }

        for item in pending {
            backfilledMachineIDs.insert(item.id)
        }

        let resolved: [(RDMachine.ID, GeoLocation)] = await withTaskGroup(of: (RDMachine.ID, GeoLocation?).self) { group in
            for item in pending.prefix(12) {
                group.addTask { [self] in
                    let geo = await lookupGeo(for: item.address)
                    return (item.id, geo)
                }
            }
            var updates: [(RDMachine.ID, GeoLocation)] = []
            for await (id, geo) in group {
                if let geo {
                    updates.append((id, geo))
                }
            }
            return updates
        }

        // Batch all resolved regions into a single store mutation instead of firing
        // one full-store objectWillChange per server while the user is on Home.
        guard !resolved.isEmpty else { return }
        await MainActor.run {
            var group = store.machineGroup
            var changed = false
            for (id, geo) in resolved {
                guard var current = group.machines.first(where: { $0.id == id }) else { continue }
                let before = current
                if current.regionCode == nil {
                    current.setGeoLocation(geo, updateRegionCode: current.explicitOrInferredRegionCode == nil)
                } else if current.regionCode == geo.regionCode {
                    current.setGeoLocation(geo, updateRegionCode: false)
                }
                if current != before {
                    group.insert(current)
                    changed = true
                }
            }
            if changed {
                store.machineGroup = group
            }
        }
    }

    // MARK: - IP Resolution & Privacy Guard

    static func cleanHost(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("["), let close = s.firstIndex(of: "]") {
            s = String(s[s.index(after: s.startIndex) ..< close])
        } else if let colon = s.firstIndex(of: ":"), s.lastIndex(of: ":") == colon {
            s = String(s[..<colon])
        }
        return s.lowercased()
    }

    static func isLocalHostname(_ host: String) -> Bool {
        host == "localhost"
            || host.hasSuffix(".local")
            || host.hasSuffix(".lan")
            || host.hasSuffix(".home")
            || host.hasSuffix(".internal")
            || host.hasSuffix(".arpa")
    }

    /// Returns true only for globally routable public IPv4 / IPv6 addresses.
    public static func isPublicRoutableIP(_ ip: String) -> Bool {
        var v4 = in_addr()
        if inet_pton(AF_INET, ip, &v4) == 1 {
            let addr = UInt32(bigEndian: v4.s_addr)
            let b0 = (addr >> 24) & 0xFF
            let b1 = (addr >> 16) & 0xFF
            if b0 == 0 || b0 == 10 || b0 == 127 { return false }
            if b0 == 100, b1 >= 64, b1 <= 127 { return false } // CGNAT / Tailscale
            if b0 == 169, b1 == 254 { return false } // Link-local
            if b0 == 172, b1 >= 16, b1 <= 31 { return false } // RFC1918
            if b0 == 192, b1 == 168 { return false } // RFC1918
            if b0 >= 224 { return false } // Multicast / reserved
            return true
        }

        var v6 = in6_addr()
        if inet_pton(AF_INET6, ip, &v6) == 1 {
            let bytes = withUnsafeBytes(of: v6) { Array($0) }
            guard bytes.count == 16 else { return false }
            // :: / ::1
            if bytes.prefix(15).allSatisfy({ $0 == 0 }), bytes[15] == 0 || bytes[15] == 1 { return false }
            // fc00::/7 (ULA)
            if (bytes[0] & 0xFE) == 0xFC { return false }
            // fe80::/10 (link-local)
            if bytes[0] == 0xFE, (bytes[1] & 0xC0) == 0x80 { return false }
            // ff00::/8 (multicast)
            if bytes[0] == 0xFF { return false }
            return true
        }

        return false
    }

    private static func resolvePublicIP(for host: String) async -> String? {
        if isPublicRoutableIP(host) {
            return host
        }
        // Reject literal private IPs without calling DNS
        var v4 = in_addr()
        var v6 = in6_addr()
        if inet_pton(AF_INET, host, &v4) == 1 || inet_pton(AF_INET6, host, &v6) == 1 {
            return nil
        }

        return await Task.detached(priority: .utility) {
            var hints = addrinfo()
            hints.ai_socktype = SOCK_STREAM
            hints.ai_family = AF_UNSPEC
            var result: UnsafeMutablePointer<addrinfo>?
            guard getaddrinfo(host, nil, &hints, &result) == 0, let first = result else {
                return nil
            }
            defer { freeaddrinfo(first) }

            var ptr: UnsafeMutablePointer<addrinfo>? = first
            var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
            while let current = ptr {
                let family = current.pointee.ai_family
                if family == AF_INET, let sa = current.pointee.ai_addr {
                    var addr = sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
                    if inet_ntop(AF_INET, &addr, &buffer, socklen_t(buffer.count)) != nil {
                        let ip = String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
                        if isPublicRoutableIP(ip) { return ip }
                    }
                } else if family == AF_INET6, let sa = current.pointee.ai_addr {
                    var addr = sa.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee.sin6_addr }
                    if inet_ntop(AF_INET6, &addr, &buffer, socklen_t(buffer.count)) != nil {
                        let ip = String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
                        if isPublicRoutableIP(ip) { return ip }
                    }
                }
                ptr = current.pointee.ai_next
            }
            return nil
        }.value
    }

    // MARK: - Lightweight HTTPS GeoIP Providers

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 4.0
        config.timeoutIntervalForResource = 5.0
        config.waitsForConnectivity = false
        return URLSession(configuration: config)
    }()

    private static func queryGeoIP(ip: String) async -> GeoLocation? {
        guard let encoded = ip.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else { return nil }

        // Provider 1: ipwho.is (returns country_code, city, latitude, longitude in one request)
        if let url = URL(string: "https://ipwho.is/\(encoded)"),
           let geo = await fetchGeoLocation(from: url)
        {
            return geo
        }

        // Provider 2: get.geojs.io (Cloudflare-backed CDN with country_code, city, lat/lon)
        if let url = URL(string: "https://get.geojs.io/v1/ip/geo/\(encoded).json"),
           let geo = await fetchGeoLocation(from: url)
        {
            return geo
        }

        // Provider 3: api.country.is (country-only fallback mapped to country hub coordinates)
        if let url = URL(string: "https://api.country.is/\(encoded)"),
           let geo = await fetchGeoLocation(from: url)
        {
            return geo
        }

        return nil
    }

    private static func fetchGeoLocation(from url: URL) async -> GeoLocation? {
        var req = URLRequest(url: url)
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await session.data(for: req),
              let http = response as? HTTPURLResponse,
              (200 ... 299).contains(http.statusCode),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }

        if let success = obj["success"] as? Bool, !success {
            return nil
        }

        let rawCode = (obj["country_code"] as? String) ?? (obj["country"] as? String)
        guard let rawCode, let code = RDMachine.normalizedISO2(rawCode) else { return nil }

        let lat = parseCoordinate(obj["latitude"])
        let lon = parseCoordinate(obj["longitude"])
        let rawCity = (obj["city"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let city = (rawCity?.isEmpty == false) ? rawCity : nil

        if let lat, let lon, (-90.0 ... 90.0).contains(lat), (-180.0 ... 180.0).contains(lon),
           !(lat == 0 && lon == 0)
        {
            return GeoLocation(regionCode: code, city: city, latitude: lat, longitude: lon)
        }
        if let fallback = GeoCatalog.coordinates(forCountry: code) {
            return GeoLocation(regionCode: code, city: city, latitude: fallback.latitude, longitude: fallback.longitude)
        }
        return nil
    }

    private static func parseCoordinate(_ raw: Any?) -> Double? {
        if let d = raw as? Double, d.isFinite { return d }
        if let n = raw as? NSNumber {
            let d = n.doubleValue
            return d.isFinite ? d : nil
        }
        if let s = raw as? String, let d = Double(s.trimmingCharacters(in: .whitespacesAndNewlines)), d.isFinite {
            return d
        }
        return nil
    }
}
