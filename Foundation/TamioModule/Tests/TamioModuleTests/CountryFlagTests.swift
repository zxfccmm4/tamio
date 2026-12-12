//
//  CountryFlagTests.swift
//  TamioModuleTests
//

@testable import TamioModule
import XCTest

final class CountryFlagTests: XCTestCase {
    func testALeadingCountryCodeInAnyCaseGivesItsFlag() {
        XCTAssertEqual(RDMachine.countryFlag(in: "JP Tokyo 1"), "🇯🇵")
        XCTAssertEqual(RDMachine.countryFlag(in: "us-sjc-docker"), "🇺🇸")
        XCTAssertEqual(RDMachine.countryFlag(in: "KR ICN ORACLE"), "🇰🇷")
        XCTAssertEqual(RDMachine.countryFlag(in: "uk_london"), "🇬🇧")
    }

    func testACapitalCodeLaterInTheLabelCounts() {
        XCTAssertEqual(RDMachine.countryFlag(in: "Docker DE Frankfurt"), "🇩🇪")
        XCTAssertEqual(RDMachine.countryFlag(in: "edge-HK-02"), "🇭🇰")
    }

    func testThreeLetterCodesCountriesCitiesAndCJKGiveFlags() {
        XCTAssertEqual(RDMachine.countryFlag(in: "HKG"), "🇭🇰")
        XCTAssertEqual(RDMachine.countryFlag(in: "Malaysia1"), "🇲🇾")
        XCTAssertEqual(RDMachine.countryFlag(in: "Malaysia2"), "🇲🇾")
        XCTAssertEqual(RDMachine.countryFlag(in: "Singapore-Prod"), "🇸🇬")
        XCTAssertEqual(RDMachine.countryFlag(in: "Tokyo-01"), "🇯🇵")
        XCTAssertEqual(RDMachine.countryFlag(in: "SGP-Edge"), "🇸🇬")
        XCTAssertEqual(RDMachine.countryFlag(in: "香港节点"), "🇭🇰")
        XCTAssertEqual(RDMachine.countryFlag(in: "新加坡主站"), "🇸🇬")
        XCTAssertEqual(RDMachine.countryFlag(in: "马来西亚"), "🇲🇾")
    }

    func testMachineInfersFromRegionCodeHostGroupAndTags() {
        var m1 = RDMachine(remoteAddress: "jp1.example.com", name: "Oracle-1")
        XCTAssertEqual(m1.countryFlag, "🇯🇵")
        m1.regionCode = "DE"
        XCTAssertEqual(m1.countryFlag, "🇩🇪")

        let m2 = RDMachine(remoteAddress: "198.51.100.10", name: "Edge-01", group: "Hong Kong")
        XCTAssertEqual(m2.countryFlag, "🇭🇰")

        var m3 = RDMachine(remoteAddress: "198.51.100.11", name: "Worker-02")
        m3.tags = ["prod", "singapore"]
        XCTAssertEqual(m3.countryFlag, "🇸🇬")
    }

    func testWordsThatAreNotCountriesGiveNone() {
        XCTAssertNil(RDMachine.countryFlag(in: "DB primary"))
        XCTAssertNil(RDMachine.countryFlag(in: "prod-web-01"))
        XCTAssertNil(RDMachine.countryFlag(in: "web in prod"))
        XCTAssertNil(RDMachine.countryFlag(in: "iStore"))
        XCTAssertNil(RDMachine.countryFlag(in: "HDNB-ESXI"))
        XCTAssertNil(RDMachine.countryFlag(in: "Primary-TrueNAS"))
        XCTAssertNil(RDMachine.countryFlag(in: ""))
        XCTAssertNil(RDMachine.countryFlag(in: "127.0.0.1"))
    }

    func testPublicRoutableIPFilterSkipsPrivateAddresses() {
        XCTAssertFalse(MachineGeoLocator.isPublicRoutableIP("127.0.0.1"))
        XCTAssertFalse(MachineGeoLocator.isPublicRoutableIP("10.2.31.25"))
        XCTAssertFalse(MachineGeoLocator.isPublicRoutableIP("192.168.31.1"))
        XCTAssertFalse(MachineGeoLocator.isPublicRoutableIP("172.16.0.1"))
        XCTAssertFalse(MachineGeoLocator.isPublicRoutableIP("100.64.0.6"))
        XCTAssertFalse(MachineGeoLocator.isPublicRoutableIP("::1"))
        XCTAssertFalse(MachineGeoLocator.isPublicRoutableIP("fe80::1"))
        XCTAssertTrue(MachineGeoLocator.isPublicRoutableIP("1.1.1.1"))
        XCTAssertTrue(MachineGeoLocator.isPublicRoutableIP("8.8.8.8"))
    }

    func testLocalAndPrivateIPServersResolveToLocalRegionFlag() {
        let expectedCode = GeoCatalog.localRegionCode()
        let expectedFlag = expectedCode.flatMap(RDMachine.flag(for:))
        XCTAssertNotNil(expectedCode)
        XCTAssertNotNil(expectedFlag)

        for host in ["127.0.0.1", "localhost", "192.168.1.50", "10.0.0.8", "172.16.4.2", "100.64.0.12", "nas.local", "::1", "fe80::1"] {
            let machine = RDMachine(remoteAddress: host, name: "HomeLab")
            XCTAssertTrue(machine.isLocalOrPrivateAddress, "Expected \(host) to be classified as local/private")
            XCTAssertEqual(machine.detectedRegionCode, expectedCode, "Expected \(host) to use local region code")
            XCTAssertEqual(machine.countryFlag, expectedFlag, "Expected \(host) to show local country flag")
        }

        // Explicit region or name clue still wins over local-IP fallback.
        let namedLocal = RDMachine(remoteAddress: "192.168.1.50", name: "JP-Gateway")
        XCTAssertEqual(namedLocal.detectedRegionCode, "JP")
        XCTAssertEqual(namedLocal.countryFlag, "🇯🇵")
    }

    func testTechAcronymsDoNotFalseMatchTinyCountriesAndCitiesWin() {
        XCTAssertNil(RDMachine.countryFlag(in: "AI-Server"))
        XCTAssertNil(RDMachine.countryFlag(in: "CI-Runner"))
        XCTAssertNil(RDMachine.countryFlag(in: "QA-Box"))
        XCTAssertNil(RDMachine.countryFlag(in: "PG-Primary"))
        XCTAssertNil(RDMachine.countryFlag(in: "CF-Worker"))
        XCTAssertNil(RDMachine.countryFlag(in: "LA-01"))
        XCTAssertNil(RDMachine.countryFlag(in: "SH-01"))
        XCTAssertNil(RDMachine.countryFlag(in: "BJ-01"))

        XCTAssertEqual(RDMachine.countryFlag(in: "AI-Tokyo"), "🇯🇵")
        XCTAssertEqual(RDMachine.countryFlag(in: "PG-Singapore"), "🇸🇬")
        XCTAssertEqual(RDMachine.countryFlag(in: "LA-LosAngeles"), "🇺🇸")
        XCTAssertEqual(RDMachine.countryFlag(in: "CF-Frankfurt"), "🇩🇪")
    }

    func testGeoCatalogResolvesCitiesExtendedCountriesAndPersistedGeoIP() throws {
        // Countries beyond the old 34-entry table must not silently fall back to Tokyo.
        let luxembourg = GeoCatalog.coordinates(forCountry: "LU")
        XCTAssertNotNil(luxembourg)
        XCTAssertEqual(try XCTUnwrap(luxembourg?.latitude), 49.61, accuracy: 0.5)
        XCTAssertEqual(try XCTUnwrap(luxembourg?.longitude), 6.13, accuracy: 0.5)

        let austria = GeoCatalog.coordinates(forCountry: "AT")
        XCTAssertNotNil(austria)
        XCTAssertEqual(try XCTUnwrap(austria?.latitude), 48.21, accuracy: 0.5)

        // City clues inside large countries resolve to the specific city rather than country default.
        let laMachine = RDMachine(remoteAddress: "198.51.100.20", name: "US-LA-01")
        let laLoc = GeoCatalog.location(for: laMachine)
        XCTAssertEqual(laLoc?.regionCode, "US")
        XCTAssertEqual(laLoc?.city, "Los Angeles")
        XCTAssertEqual(laLoc?.latitude ?? 0, 34.05, accuracy: 0.5)

        let nyMachine = RDMachine(remoteAddress: "198.51.100.21", name: "美国-纽约")
        let nyLoc = GeoCatalog.location(for: nyMachine)
        XCTAssertEqual(nyLoc?.regionCode, "US")
        XCTAssertEqual(nyLoc?.city, "New York")
        XCTAssertEqual(nyLoc?.longitude ?? 0, -74.01, accuracy: 0.5)

        let bjMachine = RDMachine(remoteAddress: "198.51.100.22", name: "CN-北京-01")
        let bjLoc = GeoCatalog.location(for: bjMachine)
        XCTAssertEqual(bjLoc?.regionCode, "CN")
        XCTAssertEqual(bjLoc?.city, "Beijing")
        XCTAssertEqual(bjLoc?.latitude ?? 0, 39.90, accuracy: 0.5)

        // Persisted GeoIP coordinates win when consistent with region, and clear on manual country change.
        var geoMachine = RDMachine(remoteAddress: "198.51.100.30", name: "Edge-Node")
        geoMachine.setGeoLocation(
            GeoLocation(regionCode: "US", city: "Dallas", latitude: 32.78, longitude: -96.80),
            updateRegionCode: true
        )
        XCTAssertEqual(geoMachine.regionCode, "US")
        XCTAssertEqual(geoMachine.geoLocation?.city, "Dallas")
        XCTAssertEqual(GeoCatalog.location(for: geoMachine)?.latitude ?? 0, 32.78, accuracy: 0.01)

        geoMachine.regionCode = "JP"
        XCTAssertNil(geoMachine.geoLocation)
        XCTAssertEqual(GeoCatalog.location(for: geoMachine)?.regionCode, "JP")
        XCTAssertEqual(GeoCatalog.location(for: geoMachine)?.latitude ?? 0, 35.68, accuracy: 0.5)

        // Local IP machine uses the caller's timezone origin.
        let shanghaiTZ = try XCTUnwrap(TimeZone(identifier: "Asia/Shanghai"))
        let localMachine = RDMachine(remoteAddress: "192.168.1.10", name: "MacMini")
        let localLoc = GeoCatalog.location(for: localMachine, timeZone: shanghaiTZ)
        XCTAssertEqual(localLoc?.regionCode, "CN")
        XCTAssertEqual(localLoc?.latitude ?? 0, 31.23, accuracy: 0.5)
        XCTAssertEqual(localLoc?.longitude ?? 0, 121.47, accuracy: 0.5)
    }
}
