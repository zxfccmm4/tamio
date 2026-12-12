//
//  GeoCatalog.swift
//  TamioModule
//
//  Shared geographic coordinates for ISO 3166-1 alpha-2 countries/territories,
//  major VPS datacenter cities, and local TimeZone/Locale origin resolution.
//  Used by both macOS and iOS 3D Globes, Flat Maps, server flags, and SSH
//  connection flight routes so every view agrees on one source of truth.
//

import Foundation

public struct GeoCoordinate: Equatable, Sendable {
    public let latitude: Double
    public let longitude: Double

    public init(latitude: Double, longitude: Double) {
        self.latitude = latitude
        self.longitude = longitude
    }
}

public struct GeoLocation: Equatable, Sendable {
    public let regionCode: String
    public let city: String?
    public let latitude: Double
    public let longitude: Double

    public init(regionCode: String, city: String? = nil, latitude: Double, longitude: Double) {
        self.regionCode = regionCode
        self.city = city
        self.latitude = latitude
        self.longitude = longitude
    }

    public var coordinate: GeoCoordinate {
        GeoCoordinate(latitude: latitude, longitude: longitude)
    }
}

public enum GeoCatalog {
    /// Localized display name for an ISO 3166-1 alpha-2 code (falls back to the code itself).
    public static func localizedCountryName(for code: String, locale: Locale = .current) -> String {
        let upper = code.uppercased()
        if let name = locale.localizedString(forRegionCode: upper), !name.isEmpty {
            return name
        }
        return upper
    }

    /// Best-effort ISO 3166-1 alpha-2 country/region code for the user's current device,
    /// checking the active IANA time zone first (so users with a different system language/region
    /// still match their physical timezone) and falling back to `Locale.region`.
    public static func localRegionCode(
        timeZone: TimeZone = .current,
        locale: Locale = .current
    ) -> String? {
        if let entry = timeZoneLocations[timeZone.identifier] {
            return entry.regionCode
        }
        if let id = locale.region?.identifier, let normalized = RDMachine.normalizedISO2(id) {
            return normalized
        }
        return nil
    }

    /// Best-effort local origin (region code, city name, and coordinates) for the current device.
    public static func currentLocalOrigin(
        timeZone: TimeZone = .current,
        locale: Locale = .current
    ) -> GeoLocation {
        let tzID = timeZone.identifier
        if let entry = timeZoneLocations[tzID] {
            return entry
        }
        if let id = locale.region?.identifier,
           let code = RDMachine.normalizedISO2(id),
           let coord = coordinates(forCountry: code)
        {
            return GeoLocation(
                regionCode: code,
                city: localizedCountryName(for: code, locale: locale),
                latitude: coord.latitude,
                longitude: coord.longitude
            )
        }
        let approxLon = max(-180.0, min(180.0, Double(timeZone.secondsFromGMT()) / 3600.0 * 15.0))
        let city = tzID.components(separatedBy: "/").last?.replacingOccurrences(of: "_", with: " ")
        return GeoLocation(
            regionCode: localRegionCode(timeZone: timeZone, locale: locale) ?? "",
            city: city,
            latitude: 30.0,
            longitude: approxLon
        )
    }

    /// Coordinates for an ISO 3166-1 alpha-2 country or territory code, or `nil` if unknown.
    public static func coordinates(forCountry code: String) -> GeoCoordinate? {
        guard let normalized = RDMachine.normalizedISO2(code) else { return nil }
        return countryCoordinates[normalized]
    }

    /// Infers a specific city's location from a free-form server label, group, tag, or hostname token
    /// (e.g. `"US-Los Angeles"`, `"洛杉矶"`, `"NYC-01"`, `"CN-北京"`, `"Osaka"`, `"Frankfurt"`).
    /// When `expectedRegion` is provided, only matches belonging to that country are returned.
    public static func cityLocation(in text: String, matchingRegion expectedRegion: String? = nil) -> GeoLocation? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let expected = expectedRegion.flatMap(RDMachine.normalizedISO2)
        let lower = trimmed.lowercased()

        // 1. Multi-word English & CJK city substrings
        for (needle, location) in citySubstringMap {
            if let expected, location.regionCode != expected { continue }
            if lower.contains(needle) {
                return location
            }
        }

        // 2. Alphabetic tokens: exact city names, 3-letter IATA / cloud codes, and uppercase-only codes
        let words = trimmed.split(whereSeparator: { !$0.isLetter }).map(String.init)
        for word in words {
            if word == word.uppercased(), let upperLoc = cityUppercaseTokenMap[word], expected == nil || upperLoc.regionCode == expected {
                return upperLoc
            }
            if let exactLoc = cityExactTokenMap[word.lowercased()], expected == nil || exactLoc.regionCode == expected {
                return exactLoc
            }
        }
        return nil
    }

    /// Infers a specific city location from a machine's metadata (name, hostname subdomain, group, tags),
    /// constrained to `expectedRegion` so a manual country override is never contradicted.
    public static func cityLocation(for machine: RDMachine, matchingRegion expectedRegion: String? = nil) -> GeoLocation? {
        if let hit = cityLocation(in: machine.name, matchingRegion: expectedRegion) { return hit }
        let cleanedHost = machine.remoteAddress.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !cleanedHost.isEmpty,
           !cleanedHost.contains(":"),
           !cleanedHost.allSatisfy({ $0.isNumber || $0 == "." }),
           let leading = cleanedHost.split(separator: ".").first,
           let hit = cityLocation(in: String(leading), matchingRegion: expectedRegion) { return hit }
        if let hit = cityLocation(in: machine.group, matchingRegion: expectedRegion) { return hit }
        for tag in machine.tags {
            if let hit = cityLocation(in: tag, matchingRegion: expectedRegion) { return hit }
        }
        return nil
    }

    /// Best-effort destination location for a server on the 3D Globe / Map / SSH Flight:
    /// 1. Persisted GeoIP coordinates when they match the resolved region.
    /// 2. City coordinates inferred from the server's name/hostname/group/tags matching the resolved region.
    /// 3. Country hub coordinates from `countryCoordinates`.
    /// Returns `nil` when the server has no known region yet.
    public static func location(
        for machine: RDMachine,
        timeZone: TimeZone = .current,
        locale: Locale = .current
    ) -> GeoLocation? {
        // Pure local/LAN servers with no explicit or inferred foreign region stay at the local origin.
        if machine.explicitOrInferredRegionCode == nil, machine.isLocalOrPrivateAddress {
            return currentLocalOrigin(timeZone: timeZone, locale: locale)
        }
        guard let code = machine.detectedRegionCode else { return nil }
        if let geo = machine.geoLocation, geo.regionCode == code {
            return geo
        }
        if let city = cityLocation(for: machine, matchingRegion: code) {
            return city
        }
        if let coord = coordinates(forCountry: code) {
            return GeoLocation(
                regionCode: code,
                city: nil,
                latitude: coord.latitude,
                longitude: coord.longitude
            )
        }
        return nil
    }

    // MARK: - IANA TimeZone -> Origin Table

    private static let timeZoneLocations: [String: GeoLocation] = [
        // China / Greater China
        "Asia/Shanghai": GeoLocation(regionCode: "CN", city: "Shanghai", latitude: 31.23, longitude: 121.47),
        "Asia/Chongqing": GeoLocation(regionCode: "CN", city: "Chongqing", latitude: 29.56, longitude: 106.55),
        "Asia/Chungking": GeoLocation(regionCode: "CN", city: "Chongqing", latitude: 29.56, longitude: 106.55),
        "Asia/Harbin": GeoLocation(regionCode: "CN", city: "Harbin", latitude: 45.80, longitude: 126.53),
        "Asia/Urumqi": GeoLocation(regionCode: "CN", city: "Urumqi", latitude: 43.83, longitude: 87.62),
        "Asia/Kashgar": GeoLocation(regionCode: "CN", city: "Kashgar", latitude: 39.47, longitude: 75.99),
        "Asia/Hong_Kong": GeoLocation(regionCode: "HK", city: "Hong Kong", latitude: 22.32, longitude: 114.17),
        "Asia/Macau": GeoLocation(regionCode: "MO", city: "Macau", latitude: 22.20, longitude: 113.54),
        "Asia/Macao": GeoLocation(regionCode: "MO", city: "Macau", latitude: 22.20, longitude: 113.54),
        "Asia/Taipei": GeoLocation(regionCode: "TW", city: "Taipei", latitude: 25.03, longitude: 121.56),
        // East & Southeast Asia
        "Asia/Tokyo": GeoLocation(regionCode: "JP", city: "Tokyo", latitude: 35.68, longitude: 139.69),
        "Asia/Seoul": GeoLocation(regionCode: "KR", city: "Seoul", latitude: 37.57, longitude: 126.98),
        "Asia/Singapore": GeoLocation(regionCode: "SG", city: "Singapore", latitude: 1.35, longitude: 103.82),
        "Asia/Kuala_Lumpur": GeoLocation(regionCode: "MY", city: "Kuala Lumpur", latitude: 3.14, longitude: 101.69),
        "Asia/Kuching": GeoLocation(regionCode: "MY", city: "Kuching", latitude: 1.55, longitude: 110.34),
        "Asia/Bangkok": GeoLocation(regionCode: "TH", city: "Bangkok", latitude: 13.76, longitude: 100.50),
        "Asia/Ho_Chi_Minh": GeoLocation(regionCode: "VN", city: "Ho Chi Minh", latitude: 10.82, longitude: 106.63),
        "Asia/Saigon": GeoLocation(regionCode: "VN", city: "Ho Chi Minh", latitude: 10.82, longitude: 106.63),
        "Asia/Jakarta": GeoLocation(regionCode: "ID", city: "Jakarta", latitude: -6.21, longitude: 106.85),
        "Asia/Makassar": GeoLocation(regionCode: "ID", city: "Makassar", latitude: -5.14, longitude: 119.43),
        "Asia/Manila": GeoLocation(regionCode: "PH", city: "Manila", latitude: 14.60, longitude: 120.98),
        "Asia/Phnom_Penh": GeoLocation(regionCode: "KH", city: "Phnom Penh", latitude: 11.56, longitude: 104.92),
        "Asia/Yangon": GeoLocation(regionCode: "MM", city: "Yangon", latitude: 16.87, longitude: 96.20),
        "Asia/Ulaanbaatar": GeoLocation(regionCode: "MN", city: "Ulaanbaatar", latitude: 47.92, longitude: 106.92),
        // South, Central & West Asia
        "Asia/Kolkata": GeoLocation(regionCode: "IN", city: "Mumbai", latitude: 19.08, longitude: 72.88),
        "Asia/Calcutta": GeoLocation(regionCode: "IN", city: "Kolkata", latitude: 22.57, longitude: 88.36),
        "Asia/Karachi": GeoLocation(regionCode: "PK", city: "Karachi", latitude: 24.86, longitude: 67.01),
        "Asia/Dhaka": GeoLocation(regionCode: "BD", city: "Dhaka", latitude: 23.81, longitude: 90.41),
        "Asia/Colombo": GeoLocation(regionCode: "LK", city: "Colombo", latitude: 6.93, longitude: 79.86),
        "Asia/Almaty": GeoLocation(regionCode: "KZ", city: "Almaty", latitude: 43.24, longitude: 76.89),
        "Asia/Tashkent": GeoLocation(regionCode: "UZ", city: "Tashkent", latitude: 41.30, longitude: 69.24),
        "Asia/Dubai": GeoLocation(regionCode: "AE", city: "Dubai", latitude: 25.20, longitude: 55.27),
        "Asia/Riyadh": GeoLocation(regionCode: "SA", city: "Riyadh", latitude: 24.71, longitude: 46.68),
        "Asia/Qatar": GeoLocation(regionCode: "QA", city: "Doha", latitude: 25.29, longitude: 51.53),
        "Asia/Jerusalem": GeoLocation(regionCode: "IL", city: "Tel Aviv", latitude: 32.09, longitude: 34.78),
        // Oceania
        "Australia/Sydney": GeoLocation(regionCode: "AU", city: "Sydney", latitude: -33.87, longitude: 151.21),
        "Australia/Melbourne": GeoLocation(regionCode: "AU", city: "Melbourne", latitude: -37.81, longitude: 144.96),
        "Australia/Brisbane": GeoLocation(regionCode: "AU", city: "Brisbane", latitude: -27.47, longitude: 153.03),
        "Australia/Perth": GeoLocation(regionCode: "AU", city: "Perth", latitude: -31.95, longitude: 115.86),
        "Australia/Adelaide": GeoLocation(regionCode: "AU", city: "Adelaide", latitude: -34.93, longitude: 138.60),
        "Pacific/Auckland": GeoLocation(regionCode: "NZ", city: "Auckland", latitude: -36.85, longitude: 174.76),
        "Pacific/Honolulu": GeoLocation(regionCode: "US", city: "Honolulu", latitude: 21.31, longitude: -157.86),
        // Americas
        "America/Los_Angeles": GeoLocation(regionCode: "US", city: "Los Angeles", latitude: 34.05, longitude: -118.24),
        "America/San_Francisco": GeoLocation(regionCode: "US", city: "San Francisco", latitude: 37.77, longitude: -122.42),
        "America/Phoenix": GeoLocation(regionCode: "US", city: "Phoenix", latitude: 33.45, longitude: -112.07),
        "America/Denver": GeoLocation(regionCode: "US", city: "Denver", latitude: 39.74, longitude: -104.99),
        "America/Chicago": GeoLocation(regionCode: "US", city: "Chicago", latitude: 41.88, longitude: -87.63),
        "America/New_York": GeoLocation(regionCode: "US", city: "New York", latitude: 40.71, longitude: -74.01),
        "America/Detroit": GeoLocation(regionCode: "US", city: "Detroit", latitude: 42.33, longitude: -83.05),
        "America/Anchorage": GeoLocation(regionCode: "US", city: "Anchorage", latitude: 61.22, longitude: -149.90),
        "America/Toronto": GeoLocation(regionCode: "CA", city: "Toronto", latitude: 43.65, longitude: -79.38),
        "America/Vancouver": GeoLocation(regionCode: "CA", city: "Vancouver", latitude: 49.28, longitude: -123.12),
        "America/Montreal": GeoLocation(regionCode: "CA", city: "Montreal", latitude: 45.50, longitude: -73.57),
        "America/Edmonton": GeoLocation(regionCode: "CA", city: "Edmonton", latitude: 53.54, longitude: -113.49),
        "America/Halifax": GeoLocation(regionCode: "CA", city: "Halifax", latitude: 44.65, longitude: -63.57),
        "America/Mexico_City": GeoLocation(regionCode: "MX", city: "Mexico City", latitude: 19.43, longitude: -99.13),
        "America/Sao_Paulo": GeoLocation(regionCode: "BR", city: "São Paulo", latitude: -23.55, longitude: -46.63),
        "America/Argentina/Buenos_Aires": GeoLocation(regionCode: "AR", city: "Buenos Aires", latitude: -34.60, longitude: -58.38),
        "America/Santiago": GeoLocation(regionCode: "CL", city: "Santiago", latitude: -33.45, longitude: -70.67),
        "America/Bogota": GeoLocation(regionCode: "CO", city: "Bogotá", latitude: 4.71, longitude: -74.07),
        "America/Lima": GeoLocation(regionCode: "PE", city: "Lima", latitude: -12.05, longitude: -77.04),
        // Europe
        "Europe/London": GeoLocation(regionCode: "GB", city: "London", latitude: 51.51, longitude: -0.13),
        "Europe/Dublin": GeoLocation(regionCode: "IE", city: "Dublin", latitude: 53.35, longitude: -6.26),
        "Europe/Lisbon": GeoLocation(regionCode: "PT", city: "Lisbon", latitude: 38.72, longitude: -9.14),
        "Europe/Madrid": GeoLocation(regionCode: "ES", city: "Madrid", latitude: 40.42, longitude: -3.70),
        "Europe/Paris": GeoLocation(regionCode: "FR", city: "Paris", latitude: 48.86, longitude: 2.35),
        "Europe/Brussels": GeoLocation(regionCode: "BE", city: "Brussels", latitude: 50.85, longitude: 4.35),
        "Europe/Amsterdam": GeoLocation(regionCode: "NL", city: "Amsterdam", latitude: 52.37, longitude: 4.90),
        "Europe/Luxembourg": GeoLocation(regionCode: "LU", city: "Luxembourg", latitude: 49.61, longitude: 6.13),
        "Europe/Berlin": GeoLocation(regionCode: "DE", city: "Berlin", latitude: 52.52, longitude: 13.40),
        "Europe/Zurich": GeoLocation(regionCode: "CH", city: "Zurich", latitude: 47.37, longitude: 8.54),
        "Europe/Vienna": GeoLocation(regionCode: "AT", city: "Vienna", latitude: 48.21, longitude: 16.37),
        "Europe/Rome": GeoLocation(regionCode: "IT", city: "Rome", latitude: 41.90, longitude: 12.50),
        "Europe/Prague": GeoLocation(regionCode: "CZ", city: "Prague", latitude: 50.08, longitude: 14.44),
        "Europe/Warsaw": GeoLocation(regionCode: "PL", city: "Warsaw", latitude: 52.23, longitude: 21.01),
        "Europe/Budapest": GeoLocation(regionCode: "HU", city: "Budapest", latitude: 47.50, longitude: 19.04),
        "Europe/Stockholm": GeoLocation(regionCode: "SE", city: "Stockholm", latitude: 59.33, longitude: 18.07),
        "Europe/Oslo": GeoLocation(regionCode: "NO", city: "Oslo", latitude: 59.91, longitude: 10.75),
        "Europe/Copenhagen": GeoLocation(regionCode: "DK", city: "Copenhagen", latitude: 55.68, longitude: 12.57),
        "Europe/Helsinki": GeoLocation(regionCode: "FI", city: "Helsinki", latitude: 60.17, longitude: 24.94),
        "Europe/Tallinn": GeoLocation(regionCode: "EE", city: "Tallinn", latitude: 59.44, longitude: 24.75),
        "Europe/Riga": GeoLocation(regionCode: "LV", city: "Riga", latitude: 56.95, longitude: 24.11),
        "Europe/Vilnius": GeoLocation(regionCode: "LT", city: "Vilnius", latitude: 54.69, longitude: 25.28),
        "Europe/Bucharest": GeoLocation(regionCode: "RO", city: "Bucharest", latitude: 44.43, longitude: 26.10),
        "Europe/Sofia": GeoLocation(regionCode: "BG", city: "Sofia", latitude: 42.70, longitude: 23.32),
        "Europe/Athens": GeoLocation(regionCode: "GR", city: "Athens", latitude: 37.98, longitude: 23.73),
        "Europe/Kyiv": GeoLocation(regionCode: "UA", city: "Kyiv", latitude: 50.45, longitude: 30.52),
        "Europe/Kiev": GeoLocation(regionCode: "UA", city: "Kyiv", latitude: 50.45, longitude: 30.52),
        "Europe/Moscow": GeoLocation(regionCode: "RU", city: "Moscow", latitude: 55.76, longitude: 37.62),
        "Europe/Istanbul": GeoLocation(regionCode: "TR", city: "Istanbul", latitude: 41.01, longitude: 28.98),
        "Atlantic/Reykjavik": GeoLocation(regionCode: "IS", city: "Reykjavik", latitude: 64.15, longitude: -21.94),
        // Africa
        "Africa/Johannesburg": GeoLocation(regionCode: "ZA", city: "Johannesburg", latitude: -26.20, longitude: 28.05),
        "Africa/Cairo": GeoLocation(regionCode: "EG", city: "Cairo", latitude: 30.04, longitude: 31.24),
        "Africa/Lagos": GeoLocation(regionCode: "NG", city: "Lagos", latitude: 6.52, longitude: 3.38),
        "Africa/Nairobi": GeoLocation(regionCode: "KE", city: "Nairobi", latitude: -1.29, longitude: 36.82),
    ]

    // MARK: - Country / Territory Hub Coordinates (ISO 3166-1 alpha-2)

    private static let countryCoordinates: [String: GeoCoordinate] = [
        // Asia-Pacific
        "JP": GeoCoordinate(latitude: 35.68, longitude: 139.69),
        "HK": GeoCoordinate(latitude: 22.32, longitude: 114.17),
        "MO": GeoCoordinate(latitude: 22.20, longitude: 113.54),
        "SG": GeoCoordinate(latitude: 1.35, longitude: 103.82),
        "MY": GeoCoordinate(latitude: 3.14, longitude: 101.69),
        "TW": GeoCoordinate(latitude: 25.03, longitude: 121.56),
        "KR": GeoCoordinate(latitude: 37.57, longitude: 126.98),
        "CN": GeoCoordinate(latitude: 31.23, longitude: 121.47),
        "IN": GeoCoordinate(latitude: 19.08, longitude: 72.88),
        "AU": GeoCoordinate(latitude: -33.87, longitude: 151.21),
        "NZ": GeoCoordinate(latitude: -36.85, longitude: 174.76),
        "VN": GeoCoordinate(latitude: 21.03, longitude: 105.85),
        "TH": GeoCoordinate(latitude: 13.76, longitude: 100.50),
        "ID": GeoCoordinate(latitude: -6.21, longitude: 106.85),
        "PH": GeoCoordinate(latitude: 14.60, longitude: 120.98),
        "KH": GeoCoordinate(latitude: 11.56, longitude: 104.92),
        "LA": GeoCoordinate(latitude: 17.97, longitude: 102.63),
        "MM": GeoCoordinate(latitude: 16.87, longitude: 96.20),
        "BN": GeoCoordinate(latitude: 4.90, longitude: 114.94),
        "PK": GeoCoordinate(latitude: 24.86, longitude: 67.01),
        "BD": GeoCoordinate(latitude: 23.81, longitude: 90.41),
        "LK": GeoCoordinate(latitude: 6.93, longitude: 79.86),
        "NP": GeoCoordinate(latitude: 27.72, longitude: 85.32),
        "MN": GeoCoordinate(latitude: 47.92, longitude: 106.92),
        "KZ": GeoCoordinate(latitude: 43.24, longitude: 76.89),
        "UZ": GeoCoordinate(latitude: 41.30, longitude: 69.24),
        "KG": GeoCoordinate(latitude: 42.87, longitude: 74.57),
        "GE": GeoCoordinate(latitude: 41.72, longitude: 44.83),
        "AM": GeoCoordinate(latitude: 40.18, longitude: 44.51),
        "AZ": GeoCoordinate(latitude: 40.41, longitude: 49.87),
        "GU": GeoCoordinate(latitude: 13.44, longitude: 144.79),
        // Americas
        "US": GeoCoordinate(latitude: 37.77, longitude: -122.42),
        "CA": GeoCoordinate(latitude: 43.65, longitude: -79.38),
        "MX": GeoCoordinate(latitude: 19.43, longitude: -99.13),
        "BR": GeoCoordinate(latitude: -23.55, longitude: -46.63),
        "AR": GeoCoordinate(latitude: -34.60, longitude: -58.38),
        "CL": GeoCoordinate(latitude: -33.45, longitude: -70.67),
        "CO": GeoCoordinate(latitude: 4.71, longitude: -74.07),
        "PE": GeoCoordinate(latitude: -12.05, longitude: -77.04),
        "UY": GeoCoordinate(latitude: -34.90, longitude: -56.16),
        "EC": GeoCoordinate(latitude: -0.18, longitude: -78.47),
        "VE": GeoCoordinate(latitude: 10.48, longitude: -66.90),
        "PA": GeoCoordinate(latitude: 8.98, longitude: -79.52),
        "CR": GeoCoordinate(latitude: 9.93, longitude: -84.09),
        "PR": GeoCoordinate(latitude: 18.47, longitude: -66.11),
        "DO": GeoCoordinate(latitude: 18.49, longitude: -69.93),
        "GT": GeoCoordinate(latitude: 14.63, longitude: -90.51),
        "BO": GeoCoordinate(latitude: -16.49, longitude: -68.12),
        "PY": GeoCoordinate(latitude: -25.26, longitude: -57.58),
        // Europe
        "GB": GeoCoordinate(latitude: 51.51, longitude: -0.13),
        "IE": GeoCoordinate(latitude: 53.35, longitude: -6.26),
        "DE": GeoCoordinate(latitude: 50.11, longitude: 8.68),
        "FR": GeoCoordinate(latitude: 48.86, longitude: 2.35),
        "NL": GeoCoordinate(latitude: 52.37, longitude: 4.90),
        "BE": GeoCoordinate(latitude: 50.85, longitude: 4.35),
        "LU": GeoCoordinate(latitude: 49.61, longitude: 6.13),
        "CH": GeoCoordinate(latitude: 47.37, longitude: 8.54),
        "AT": GeoCoordinate(latitude: 48.21, longitude: 16.37),
        "IT": GeoCoordinate(latitude: 45.46, longitude: 9.19),
        "ES": GeoCoordinate(latitude: 40.42, longitude: -3.70),
        "PT": GeoCoordinate(latitude: 38.72, longitude: -9.14),
        "SE": GeoCoordinate(latitude: 59.33, longitude: 18.07),
        "NO": GeoCoordinate(latitude: 59.91, longitude: 10.75),
        "DK": GeoCoordinate(latitude: 55.68, longitude: 12.57),
        "FI": GeoCoordinate(latitude: 60.17, longitude: 24.94),
        "IS": GeoCoordinate(latitude: 64.15, longitude: -21.94),
        "PL": GeoCoordinate(latitude: 52.23, longitude: 21.01),
        "CZ": GeoCoordinate(latitude: 50.08, longitude: 14.44),
        "SK": GeoCoordinate(latitude: 48.15, longitude: 17.11),
        "HU": GeoCoordinate(latitude: 47.50, longitude: 19.04),
        "RO": GeoCoordinate(latitude: 44.43, longitude: 26.10),
        "BG": GeoCoordinate(latitude: 42.70, longitude: 23.32),
        "GR": GeoCoordinate(latitude: 37.98, longitude: 23.73),
        "HR": GeoCoordinate(latitude: 45.81, longitude: 15.98),
        "SI": GeoCoordinate(latitude: 46.06, longitude: 14.51),
        "RS": GeoCoordinate(latitude: 44.79, longitude: 20.45),
        "BA": GeoCoordinate(latitude: 43.86, longitude: 18.41),
        "AL": GeoCoordinate(latitude: 41.33, longitude: 19.82),
        "MK": GeoCoordinate(latitude: 42.00, longitude: 21.43),
        "ME": GeoCoordinate(latitude: 42.44, longitude: 19.26),
        "EE": GeoCoordinate(latitude: 59.44, longitude: 24.75),
        "LV": GeoCoordinate(latitude: 56.95, longitude: 24.11),
        "LT": GeoCoordinate(latitude: 54.69, longitude: 25.28),
        "UA": GeoCoordinate(latitude: 50.45, longitude: 30.52),
        "MD": GeoCoordinate(latitude: 47.01, longitude: 28.86),
        "BY": GeoCoordinate(latitude: 53.90, longitude: 27.57),
        "RU": GeoCoordinate(latitude: 55.76, longitude: 37.62),
        "TR": GeoCoordinate(latitude: 41.01, longitude: 28.98),
        "CY": GeoCoordinate(latitude: 35.19, longitude: 33.38),
        "MT": GeoCoordinate(latitude: 35.90, longitude: 14.51),
        "MC": GeoCoordinate(latitude: 43.74, longitude: 7.42),
        "LI": GeoCoordinate(latitude: 47.14, longitude: 9.52),
        "AD": GeoCoordinate(latitude: 42.51, longitude: 1.52),
        // Middle East & Africa
        "AE": GeoCoordinate(latitude: 25.20, longitude: 55.27),
        "SA": GeoCoordinate(latitude: 24.71, longitude: 46.68),
        "IL": GeoCoordinate(latitude: 32.09, longitude: 34.78),
        "QA": GeoCoordinate(latitude: 25.29, longitude: 51.53),
        "BH": GeoCoordinate(latitude: 26.23, longitude: 50.59),
        "KW": GeoCoordinate(latitude: 29.38, longitude: 47.98),
        "OM": GeoCoordinate(latitude: 23.59, longitude: 58.41),
        "JO": GeoCoordinate(latitude: 31.95, longitude: 35.93),
        "IQ": GeoCoordinate(latitude: 33.31, longitude: 44.37),
        "IR": GeoCoordinate(latitude: 35.69, longitude: 51.39),
        "ZA": GeoCoordinate(latitude: -26.20, longitude: 28.05),
        "EG": GeoCoordinate(latitude: 30.04, longitude: 31.24),
        "MA": GeoCoordinate(latitude: 33.57, longitude: -7.59),
        "TN": GeoCoordinate(latitude: 36.81, longitude: 10.18),
        "DZ": GeoCoordinate(latitude: 36.75, longitude: 3.06),
        "NG": GeoCoordinate(latitude: 6.52, longitude: 3.38),
        "KE": GeoCoordinate(latitude: -1.29, longitude: 36.82),
        "GH": GeoCoordinate(latitude: 5.60, longitude: -0.19),
        "ET": GeoCoordinate(latitude: 9.03, longitude: 38.74),
        "MU": GeoCoordinate(latitude: -20.16, longitude: 57.50),
    ]

    // MARK: - City Clues (for servers whose name/hostname specifies a city)

    private static let cityUppercaseTokenMap: [String: GeoLocation] = [
        "CAN": GeoLocation(regionCode: "CN", city: "Guangzhou", latitude: 23.13, longitude: 113.26),
        "SIN": GeoLocation(regionCode: "SG", city: "Singapore", latitude: 1.35, longitude: 103.82),
        "SEA": GeoLocation(regionCode: "US", city: "Seattle", latitude: 47.61, longitude: -122.33),
        "LA": GeoLocation(regionCode: "US", city: "Los Angeles", latitude: 34.05, longitude: -118.24),
        "NY": GeoLocation(regionCode: "US", city: "New York", latitude: 40.71, longitude: -74.01),
        "CHI": GeoLocation(regionCode: "US", city: "Chicago", latitude: 41.88, longitude: -87.63),
        "DAL": GeoLocation(regionCode: "US", city: "Dallas", latitude: 32.78, longitude: -96.80),
        "MIA": GeoLocation(regionCode: "US", city: "Miami", latitude: 25.76, longitude: -80.19),
        "ATL": GeoLocation(regionCode: "US", city: "Atlanta", latitude: 33.75, longitude: -84.39),
        "LAS": GeoLocation(regionCode: "US", city: "Las Vegas", latitude: 36.17, longitude: -115.14),
        "DEN": GeoLocation(regionCode: "US", city: "Denver", latitude: 39.74, longitude: -104.99),
        "BOS": GeoLocation(regionCode: "US", city: "Boston", latitude: 42.36, longitude: -71.06),
        "WAS": GeoLocation(regionCode: "US", city: "Washington", latitude: 38.91, longitude: -77.04),
        "HOU": GeoLocation(regionCode: "US", city: "Houston", latitude: 29.76, longitude: -95.37),
        "PHX": GeoLocation(regionCode: "US", city: "Phoenix", latitude: 33.45, longitude: -112.07),
        "MAN": GeoLocation(regionCode: "GB", city: "Manchester", latitude: 53.48, longitude: -2.24),
        "PAR": GeoLocation(regionCode: "FR", city: "Paris", latitude: 48.86, longitude: 2.35),
        "BER": GeoLocation(regionCode: "DE", city: "Berlin", latitude: 52.52, longitude: 13.40),
        "PER": GeoLocation(regionCode: "AU", city: "Perth", latitude: -31.95, longitude: 115.86),
        "BJ": GeoLocation(regionCode: "CN", city: "Beijing", latitude: 39.90, longitude: 116.40),
        "SH": GeoLocation(regionCode: "CN", city: "Shanghai", latitude: 31.23, longitude: 121.47),
        "SZ": GeoLocation(regionCode: "CN", city: "Shenzhen", latitude: 22.54, longitude: 114.06),
        "GZ": GeoLocation(regionCode: "CN", city: "Guangzhou", latitude: 23.13, longitude: 113.26),
        "HZ": GeoLocation(regionCode: "CN", city: "Hangzhou", latitude: 30.27, longitude: 120.16),
    ]

    private static let cityExactTokenMap: [String: GeoLocation] = [
        // Japan
        "tokyo": GeoLocation(regionCode: "JP", city: "Tokyo", latitude: 35.68, longitude: 139.69),
        "nrt": GeoLocation(regionCode: "JP", city: "Tokyo", latitude: 35.68, longitude: 139.69),
        "hnd": GeoLocation(regionCode: "JP", city: "Tokyo", latitude: 35.68, longitude: 139.69),
        "tyo": GeoLocation(regionCode: "JP", city: "Tokyo", latitude: 35.68, longitude: 139.69),
        "osaka": GeoLocation(regionCode: "JP", city: "Osaka", latitude: 34.69, longitude: 135.50),
        "kix": GeoLocation(regionCode: "JP", city: "Osaka", latitude: 34.69, longitude: 135.50),
        // Greater China
        "beijing": GeoLocation(regionCode: "CN", city: "Beijing", latitude: 39.90, longitude: 116.40),
        "pek": GeoLocation(regionCode: "CN", city: "Beijing", latitude: 39.90, longitude: 116.40),
        "shanghai": GeoLocation(regionCode: "CN", city: "Shanghai", latitude: 31.23, longitude: 121.47),
        "pvg": GeoLocation(regionCode: "CN", city: "Shanghai", latitude: 31.23, longitude: 121.47),
        "shenzhen": GeoLocation(regionCode: "CN", city: "Shenzhen", latitude: 22.54, longitude: 114.06),
        "szx": GeoLocation(regionCode: "CN", city: "Shenzhen", latitude: 22.54, longitude: 114.06),
        "guangzhou": GeoLocation(regionCode: "CN", city: "Guangzhou", latitude: 23.13, longitude: 113.26),
        "hangzhou": GeoLocation(regionCode: "CN", city: "Hangzhou", latitude: 30.27, longitude: 120.16),
        "hgh": GeoLocation(regionCode: "CN", city: "Hangzhou", latitude: 30.27, longitude: 120.16),
        "chengdu": GeoLocation(regionCode: "CN", city: "Chengdu", latitude: 30.57, longitude: 104.07),
        "nanjing": GeoLocation(regionCode: "CN", city: "Nanjing", latitude: 32.06, longitude: 118.80),
        "qingdao": GeoLocation(regionCode: "CN", city: "Qingdao", latitude: 36.07, longitude: 120.38),
        "hongkong": GeoLocation(regionCode: "HK", city: "Hong Kong", latitude: 22.32, longitude: 114.17),
        "hkg": GeoLocation(regionCode: "HK", city: "Hong Kong", latitude: 22.32, longitude: 114.17),
        "taipei": GeoLocation(regionCode: "TW", city: "Taipei", latitude: 25.03, longitude: 121.56),
        "tpe": GeoLocation(regionCode: "TW", city: "Taipei", latitude: 25.03, longitude: 121.56),
        // Asia-Pacific
        "seoul": GeoLocation(regionCode: "KR", city: "Seoul", latitude: 37.57, longitude: 126.98),
        "icn": GeoLocation(regionCode: "KR", city: "Seoul", latitude: 37.57, longitude: 126.98),
        "chuncheon": GeoLocation(regionCode: "KR", city: "Chuncheon", latitude: 37.88, longitude: 127.73),
        "singapore": GeoLocation(regionCode: "SG", city: "Singapore", latitude: 1.35, longitude: 103.82),
        "sgp": GeoLocation(regionCode: "SG", city: "Singapore", latitude: 1.35, longitude: 103.82),
        "kul": GeoLocation(regionCode: "MY", city: "Kuala Lumpur", latitude: 3.14, longitude: 101.69),
        "kualalumpur": GeoLocation(regionCode: "MY", city: "Kuala Lumpur", latitude: 3.14, longitude: 101.69),
        "mumbai": GeoLocation(regionCode: "IN", city: "Mumbai", latitude: 19.08, longitude: 72.88),
        "bom": GeoLocation(regionCode: "IN", city: "Mumbai", latitude: 19.08, longitude: 72.88),
        "bangalore": GeoLocation(regionCode: "IN", city: "Bengaluru", latitude: 12.97, longitude: 77.59),
        "blr": GeoLocation(regionCode: "IN", city: "Bengaluru", latitude: 12.97, longitude: 77.59),
        "delhi": GeoLocation(regionCode: "IN", city: "Delhi", latitude: 28.61, longitude: 77.21),
        "hyderabad": GeoLocation(regionCode: "IN", city: "Hyderabad", latitude: 17.39, longitude: 78.49),
        "sydney": GeoLocation(regionCode: "AU", city: "Sydney", latitude: -33.87, longitude: 151.21),
        "syd": GeoLocation(regionCode: "AU", city: "Sydney", latitude: -33.87, longitude: 151.21),
        "melbourne": GeoLocation(regionCode: "AU", city: "Melbourne", latitude: -37.81, longitude: 144.96),
        "mel": GeoLocation(regionCode: "AU", city: "Melbourne", latitude: -37.81, longitude: 144.96),
        "auckland": GeoLocation(regionCode: "NZ", city: "Auckland", latitude: -36.85, longitude: 174.76),
        "akl": GeoLocation(regionCode: "NZ", city: "Auckland", latitude: -36.85, longitude: 174.76),
        "hanoi": GeoLocation(regionCode: "VN", city: "Hanoi", latitude: 21.03, longitude: 105.85),
        "sgn": GeoLocation(regionCode: "VN", city: "Ho Chi Minh", latitude: 10.82, longitude: 106.63),
        "bangkok": GeoLocation(regionCode: "TH", city: "Bangkok", latitude: 13.76, longitude: 100.50),
        "bkk": GeoLocation(regionCode: "TH", city: "Bangkok", latitude: 13.76, longitude: 100.50),
        "jakarta": GeoLocation(regionCode: "ID", city: "Jakarta", latitude: -6.21, longitude: 106.85),
        "cgk": GeoLocation(regionCode: "ID", city: "Jakarta", latitude: -6.21, longitude: 106.85),
        "manila": GeoLocation(regionCode: "PH", city: "Manila", latitude: 14.60, longitude: 120.98),
        "mnl": GeoLocation(regionCode: "PH", city: "Manila", latitude: 14.60, longitude: 120.98),
        // US & Canada
        "sjc": GeoLocation(regionCode: "US", city: "San Jose", latitude: 37.34, longitude: -121.89),
        "sanjose": GeoLocation(regionCode: "US", city: "San Jose", latitude: 37.34, longitude: -121.89),
        "silicon": GeoLocation(regionCode: "US", city: "San Jose", latitude: 37.34, longitude: -121.89),
        "fremont": GeoLocation(regionCode: "US", city: "Fremont", latitude: 37.55, longitude: -121.99),
        "sfo": GeoLocation(regionCode: "US", city: "San Francisco", latitude: 37.77, longitude: -122.42),
        "sanfrancisco": GeoLocation(regionCode: "US", city: "San Francisco", latitude: 37.77, longitude: -122.42),
        "lax": GeoLocation(regionCode: "US", city: "Los Angeles", latitude: 34.05, longitude: -118.24),
        "losangeles": GeoLocation(regionCode: "US", city: "Los Angeles", latitude: 34.05, longitude: -118.24),
        "seattle": GeoLocation(regionCode: "US", city: "Seattle", latitude: 47.61, longitude: -122.33),
        "oregon": GeoLocation(regionCode: "US", city: "Oregon", latitude: 45.52, longitude: -122.68),
        "portland": GeoLocation(regionCode: "US", city: "Portland", latitude: 45.52, longitude: -122.68),
        "phoenix": GeoLocation(regionCode: "US", city: "Phoenix", latitude: 33.45, longitude: -112.07),
        "dallas": GeoLocation(regionCode: "US", city: "Dallas", latitude: 32.78, longitude: -96.80),
        "dfw": GeoLocation(regionCode: "US", city: "Dallas", latitude: 32.78, longitude: -96.80),
        "chicago": GeoLocation(regionCode: "US", city: "Chicago", latitude: 41.88, longitude: -87.63),
        "ord": GeoLocation(regionCode: "US", city: "Chicago", latitude: 41.88, longitude: -87.63),
        "nyc": GeoLocation(regionCode: "US", city: "New York", latitude: 40.71, longitude: -74.01),
        "newyork": GeoLocation(regionCode: "US", city: "New York", latitude: 40.71, longitude: -74.01),
        "ewr": GeoLocation(regionCode: "US", city: "Newark", latitude: 40.74, longitude: -74.17),
        "newark": GeoLocation(regionCode: "US", city: "Newark", latitude: 40.74, longitude: -74.17),
        "iad": GeoLocation(regionCode: "US", city: "Ashburn", latitude: 39.04, longitude: -77.49),
        "ashburn": GeoLocation(regionCode: "US", city: "Ashburn", latitude: 39.04, longitude: -77.49),
        "virginia": GeoLocation(regionCode: "US", city: "Ashburn", latitude: 39.04, longitude: -77.49),
        "atlanta": GeoLocation(regionCode: "US", city: "Atlanta", latitude: 33.75, longitude: -84.39),
        "miami": GeoLocation(regionCode: "US", city: "Miami", latitude: 25.76, longitude: -80.19),
        "toronto": GeoLocation(regionCode: "CA", city: "Toronto", latitude: 43.65, longitude: -79.38),
        "yyz": GeoLocation(regionCode: "CA", city: "Toronto", latitude: 43.65, longitude: -79.38),
        "vancouver": GeoLocation(regionCode: "CA", city: "Vancouver", latitude: 49.28, longitude: -123.12),
        "yvr": GeoLocation(regionCode: "CA", city: "Vancouver", latitude: 49.28, longitude: -123.12),
        "montreal": GeoLocation(regionCode: "CA", city: "Montreal", latitude: 45.50, longitude: -73.57),
        "yul": GeoLocation(regionCode: "CA", city: "Montreal", latitude: 45.50, longitude: -73.57),
        "saopaulo": GeoLocation(regionCode: "BR", city: "São Paulo", latitude: -23.55, longitude: -46.63),
        "gru": GeoLocation(regionCode: "BR", city: "São Paulo", latitude: -23.55, longitude: -46.63),
        // Europe, Middle East & Africa
        "london": GeoLocation(regionCode: "GB", city: "London", latitude: 51.51, longitude: -0.13),
        "lhr": GeoLocation(regionCode: "GB", city: "London", latitude: 51.51, longitude: -0.13),
        "lon": GeoLocation(regionCode: "GB", city: "London", latitude: 51.51, longitude: -0.13),
        "manchester": GeoLocation(regionCode: "GB", city: "Manchester", latitude: 53.48, longitude: -2.24),
        "frankfurt": GeoLocation(regionCode: "DE", city: "Frankfurt", latitude: 50.11, longitude: 8.68),
        "fra": GeoLocation(regionCode: "DE", city: "Frankfurt", latitude: 50.11, longitude: 8.68),
        "berlin": GeoLocation(regionCode: "DE", city: "Berlin", latitude: 52.52, longitude: 13.40),
        "munich": GeoLocation(regionCode: "DE", city: "Munich", latitude: 48.14, longitude: 11.58),
        "falkenstein": GeoLocation(regionCode: "DE", city: "Falkenstein", latitude: 50.48, longitude: 12.37),
        "nuremberg": GeoLocation(regionCode: "DE", city: "Nuremberg", latitude: 49.45, longitude: 11.08),
        "paris": GeoLocation(regionCode: "FR", city: "Paris", latitude: 48.86, longitude: 2.35),
        "cdg": GeoLocation(regionCode: "FR", city: "Paris", latitude: 48.86, longitude: 2.35),
        "marseille": GeoLocation(regionCode: "FR", city: "Marseille", latitude: 43.30, longitude: 5.37),
        "amsterdam": GeoLocation(regionCode: "NL", city: "Amsterdam", latitude: 52.37, longitude: 4.90),
        "ams": GeoLocation(regionCode: "NL", city: "Amsterdam", latitude: 52.37, longitude: 4.90),
        "zurich": GeoLocation(regionCode: "CH", city: "Zurich", latitude: 47.37, longitude: 8.54),
        "zrh": GeoLocation(regionCode: "CH", city: "Zurich", latitude: 47.37, longitude: 8.54),
        "stockholm": GeoLocation(regionCode: "SE", city: "Stockholm", latitude: 59.33, longitude: 18.07),
        "arn": GeoLocation(regionCode: "SE", city: "Stockholm", latitude: 59.33, longitude: 18.07),
        "helsinki": GeoLocation(regionCode: "FI", city: "Helsinki", latitude: 60.17, longitude: 24.94),
        "hel": GeoLocation(regionCode: "FI", city: "Helsinki", latitude: 60.17, longitude: 24.94),
        "oslo": GeoLocation(regionCode: "NO", city: "Oslo", latitude: 59.91, longitude: 10.75),
        "warsaw": GeoLocation(regionCode: "PL", city: "Warsaw", latitude: 52.23, longitude: 21.01),
        "waw": GeoLocation(regionCode: "PL", city: "Warsaw", latitude: 52.23, longitude: 21.01),
        "milan": GeoLocation(regionCode: "IT", city: "Milan", latitude: 45.46, longitude: 9.19),
        "mil": GeoLocation(regionCode: "IT", city: "Milan", latitude: 45.46, longitude: 9.19),
        "madrid": GeoLocation(regionCode: "ES", city: "Madrid", latitude: 40.42, longitude: -3.70),
        "mad": GeoLocation(regionCode: "ES", city: "Madrid", latitude: 40.42, longitude: -3.70),
        "dublin": GeoLocation(regionCode: "IE", city: "Dublin", latitude: 53.35, longitude: -6.26),
        "dub": GeoLocation(regionCode: "IE", city: "Dublin", latitude: 53.35, longitude: -6.26),
        "moscow": GeoLocation(regionCode: "RU", city: "Moscow", latitude: 55.76, longitude: 37.62),
        "svo": GeoLocation(regionCode: "RU", city: "Moscow", latitude: 55.76, longitude: 37.62),
        "mow": GeoLocation(regionCode: "RU", city: "Moscow", latitude: 55.76, longitude: 37.62),
        "istanbul": GeoLocation(regionCode: "TR", city: "Istanbul", latitude: 41.01, longitude: 28.98),
        "ist": GeoLocation(regionCode: "TR", city: "Istanbul", latitude: 41.01, longitude: 28.98),
        "dubai": GeoLocation(regionCode: "AE", city: "Dubai", latitude: 25.20, longitude: 55.27),
        "dxb": GeoLocation(regionCode: "AE", city: "Dubai", latitude: 25.20, longitude: 55.27),
        "johannesburg": GeoLocation(regionCode: "ZA", city: "Johannesburg", latitude: -26.20, longitude: 28.05),
    ]

    private static let citySubstringMap: [(String, GeoLocation)] = [
        ("hong kong", GeoLocation(regionCode: "HK", city: "Hong Kong", latitude: 22.32, longitude: 114.17)),
        ("香港", GeoLocation(regionCode: "HK", city: "Hong Kong", latitude: 22.32, longitude: 114.17)),
        ("澳门", GeoLocation(regionCode: "MO", city: "Macau", latitude: 22.20, longitude: 113.54)),
        ("澳門", GeoLocation(regionCode: "MO", city: "Macau", latitude: 22.20, longitude: 113.54)),
        ("东京", GeoLocation(regionCode: "JP", city: "Tokyo", latitude: 35.68, longitude: 139.69)),
        ("東京", GeoLocation(regionCode: "JP", city: "Tokyo", latitude: 35.68, longitude: 139.69)),
        ("大阪", GeoLocation(regionCode: "JP", city: "Osaka", latitude: 34.69, longitude: 135.50)),
        ("埼玉", GeoLocation(regionCode: "JP", city: "Saitama", latitude: 35.86, longitude: 139.65)),
        ("台北", GeoLocation(regionCode: "TW", city: "Taipei", latitude: 25.03, longitude: 121.56)),
        ("臺北", GeoLocation(regionCode: "TW", city: "Taipei", latitude: 25.03, longitude: 121.56)),
        ("彰化", GeoLocation(regionCode: "TW", city: "Changhua", latitude: 24.05, longitude: 120.52)),
        ("首尔", GeoLocation(regionCode: "KR", city: "Seoul", latitude: 37.57, longitude: 126.98)),
        ("首爾", GeoLocation(regionCode: "KR", city: "Seoul", latitude: 37.57, longitude: 126.98)),
        ("春川", GeoLocation(regionCode: "KR", city: "Chuncheon", latitude: 37.88, longitude: 127.73)),
        ("吉隆坡", GeoLocation(regionCode: "MY", city: "Kuala Lumpur", latitude: 3.14, longitude: 101.69)),
        ("北京", GeoLocation(regionCode: "CN", city: "Beijing", latitude: 39.90, longitude: 116.40)),
        ("上海", GeoLocation(regionCode: "CN", city: "Shanghai", latitude: 31.23, longitude: 121.47)),
        ("深圳", GeoLocation(regionCode: "CN", city: "Shenzhen", latitude: 22.54, longitude: 114.06)),
        ("广州", GeoLocation(regionCode: "CN", city: "Guangzhou", latitude: 23.13, longitude: 113.26)),
        ("廣州", GeoLocation(regionCode: "CN", city: "Guangzhou", latitude: 23.13, longitude: 113.26)),
        ("杭州", GeoLocation(regionCode: "CN", city: "Hangzhou", latitude: 30.27, longitude: 120.16)),
        ("成都", GeoLocation(regionCode: "CN", city: "Chengdu", latitude: 30.57, longitude: 104.07)),
        ("南京", GeoLocation(regionCode: "CN", city: "Nanjing", latitude: 32.06, longitude: 118.80)),
        ("los angeles", GeoLocation(regionCode: "US", city: "Los Angeles", latitude: 34.05, longitude: -118.24)),
        ("洛杉矶", GeoLocation(regionCode: "US", city: "Los Angeles", latitude: 34.05, longitude: -118.24)),
        ("洛杉磯", GeoLocation(regionCode: "US", city: "Los Angeles", latitude: 34.05, longitude: -118.24)),
        ("san jose", GeoLocation(regionCode: "US", city: "San Jose", latitude: 37.34, longitude: -121.89)),
        ("silicon valley", GeoLocation(regionCode: "US", city: "San Jose", latitude: 37.34, longitude: -121.89)),
        ("圣何塞", GeoLocation(regionCode: "US", city: "San Jose", latitude: 37.34, longitude: -121.89)),
        ("聖荷西", GeoLocation(regionCode: "US", city: "San Jose", latitude: 37.34, longitude: -121.89)),
        ("san francisco", GeoLocation(regionCode: "US", city: "San Francisco", latitude: 37.77, longitude: -122.42)),
        ("旧金山", GeoLocation(regionCode: "US", city: "San Francisco", latitude: 37.77, longitude: -122.42)),
        ("舊金山", GeoLocation(regionCode: "US", city: "San Francisco", latitude: 37.77, longitude: -122.42)),
        ("西雅图", GeoLocation(regionCode: "US", city: "Seattle", latitude: 47.61, longitude: -122.33)),
        ("西雅圖", GeoLocation(regionCode: "US", city: "Seattle", latitude: 47.61, longitude: -122.33)),
        ("new york", GeoLocation(regionCode: "US", city: "New York", latitude: 40.71, longitude: -74.01)),
        ("纽约", GeoLocation(regionCode: "US", city: "New York", latitude: 40.71, longitude: -74.01)),
        ("紐約", GeoLocation(regionCode: "US", city: "New York", latitude: 40.71, longitude: -74.01)),
        ("美东", GeoLocation(regionCode: "US", city: "New York", latitude: 40.71, longitude: -74.01)),
        ("美東", GeoLocation(regionCode: "US", city: "New York", latitude: 40.71, longitude: -74.01)),
        ("美西", GeoLocation(regionCode: "US", city: "Los Angeles", latitude: 34.05, longitude: -118.24)),
        ("达拉斯", GeoLocation(regionCode: "US", city: "Dallas", latitude: 32.78, longitude: -96.80)),
        ("芝加哥", GeoLocation(regionCode: "US", city: "Chicago", latitude: 41.88, longitude: -87.63)),
        ("凤凰城", GeoLocation(regionCode: "US", city: "Phoenix", latitude: 33.45, longitude: -112.07)),
        ("多伦多", GeoLocation(regionCode: "CA", city: "Toronto", latitude: 43.65, longitude: -79.38)),
        ("多倫多", GeoLocation(regionCode: "CA", city: "Toronto", latitude: 43.65, longitude: -79.38)),
        ("温哥华", GeoLocation(regionCode: "CA", city: "Vancouver", latitude: 49.28, longitude: -123.12)),
        ("溫哥華", GeoLocation(regionCode: "CA", city: "Vancouver", latitude: 49.28, longitude: -123.12)),
        ("伦敦", GeoLocation(regionCode: "GB", city: "London", latitude: 51.51, longitude: -0.13)),
        ("倫敦", GeoLocation(regionCode: "GB", city: "London", latitude: 51.51, longitude: -0.13)),
        ("法兰克福", GeoLocation(regionCode: "DE", city: "Frankfurt", latitude: 50.11, longitude: 8.68)),
        ("法蘭克福", GeoLocation(regionCode: "DE", city: "Frankfurt", latitude: 50.11, longitude: 8.68)),
        ("柏林", GeoLocation(regionCode: "DE", city: "Berlin", latitude: 52.52, longitude: 13.40)),
        ("慕尼黑", GeoLocation(regionCode: "DE", city: "Munich", latitude: 48.14, longitude: 11.58)),
        ("巴黎", GeoLocation(regionCode: "FR", city: "Paris", latitude: 48.86, longitude: 2.35)),
        ("阿姆斯特丹", GeoLocation(regionCode: "NL", city: "Amsterdam", latitude: 52.37, longitude: 4.90)),
        ("苏黎世", GeoLocation(regionCode: "CH", city: "Zurich", latitude: 47.37, longitude: 8.54)),
        ("蘇黎世", GeoLocation(regionCode: "CH", city: "Zurich", latitude: 47.37, longitude: 8.54)),
        ("赫尔辛基", GeoLocation(regionCode: "FI", city: "Helsinki", latitude: 60.17, longitude: 24.94)),
        ("悉尼", GeoLocation(regionCode: "AU", city: "Sydney", latitude: -33.87, longitude: 151.21)),
        ("墨尔本", GeoLocation(regionCode: "AU", city: "Melbourne", latitude: -37.81, longitude: 144.96)),
        ("奥克兰", GeoLocation(regionCode: "NZ", city: "Auckland", latitude: -36.85, longitude: 174.76)),
        ("莫斯科", GeoLocation(regionCode: "RU", city: "Moscow", latitude: 55.76, longitude: 37.62)),
        ("孟买", GeoLocation(regionCode: "IN", city: "Mumbai", latitude: 19.08, longitude: 72.88)),
        ("孟買", GeoLocation(regionCode: "IN", city: "Mumbai", latitude: 19.08, longitude: 72.88)),
        ("曼谷", GeoLocation(regionCode: "TH", city: "Bangkok", latitude: 13.76, longitude: 100.50)),
        ("圣保罗", GeoLocation(regionCode: "BR", city: "São Paulo", latitude: -23.55, longitude: -46.63)),
        ("迪拜", GeoLocation(regionCode: "AE", city: "Dubai", latitude: 25.20, longitude: 55.27)),
        ("杜拜", GeoLocation(regionCode: "AE", city: "Dubai", latitude: 25.20, longitude: 55.27)),
    ]
}
