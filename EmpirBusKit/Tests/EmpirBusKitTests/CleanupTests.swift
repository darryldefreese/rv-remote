import XCTest
@testable import EmpirBusKit

/// Profile cleanup (Climate shows Temperature/Setpoint once; Standby, charge/solar-history rows gone).
final class CleanupTests: XCTestCase {
    func build() throws -> (CoachProfile, [CatalogTab]) {
        let signals = try JSONDecoder().decode([Signal].self, from: fixture("signal-info"))
        let profile = try JSONDecoder().decode(CoachProfile.self, from: fixture("profile"))
        return (profile, Catalog.build(signals: signals, profile: profile))
    }

    func testSetpointAndTemperatureAreNotListedRows() throws {
        let (profile, tabs) = try build()
        let climate = tabs.first { $0.id == "climate" }!
        XCTAssertFalse(climate.sections.contains { $0.name == "Temperature" })
        let ids = Set(climate.sections.flatMap(\.items).map(\.id))
        XCTAssertFalse(ids.contains(71)); XCTAssertFalse(ids.contains(94))
        // still available to the header
        XCTAssertEqual(profile.dashboard?["setpoint"], 71)
        XCTAssertEqual(profile.dashboard?["interiorTemp"], 94)
        XCTAssertEqual(profile.dashboard?["setpointUp"], 61)
        XCTAssertEqual(profile.dashboard?["setpointDown"], 62)
    }

    func testRemovedChannelsAreGoneEverywhere() throws {
        let (profile, tabs) = try build()
        let shown = Set(tabs.flatMap(\.sections).flatMap(\.items).map(\.id))
        for id in [117, 105, 106, 125, 126, 128, 129] {
            XCTAssertFalse(shown.contains(id), "\(id) should not be shown")
            XCTAssertTrue(profile.hidden.contains(id), "\(id) should be hidden, not fall into Other")
        }
        XCTAssertNil(profile.dashboard?["timberlineBurnerStandby"])
        // the blank water readings stay as they were (listed, but hidden at runtime while blank)
        XCTAssertTrue(shown.contains(113)); XCTAssertTrue(shown.contains(114))
    }

    func testSolarCardHiddenWhenOnlyChargingLamp() throws {
        let (_, tabs) = try build()
        let solar = tabs.flatMap(\.sections).first { $0.name == "Solar" }!
        XCTAssertEqual(solar.hideIfOnly, [140])
        XCTAssertTrue(solar.isHidden(visibleIDs: [140]))
        XCTAssertTrue(solar.isHidden(visibleIDs: []))
        XCTAssertFalse(solar.isHidden(visibleIDs: [140, 134]))
        XCTAssertFalse(solar.isHidden(visibleIDs: [134]))
        let other = tabs.flatMap(\.sections).first { $0.name == "Battery" }!
        XCTAssertFalse(other.isHidden(visibleIDs: [222]))
    }

    func testTimberlineNoLongerReportsStandby() {
        var st: [Int: ChannelState] = [:]
        func on(_ id: Int) { var s = ChannelState(id: id); s.apply(StatusUpdate(id: id, family: .momentary, flags: StatusFlags(byte: 1), valueType: nil, rawValue: nil)); st[id] = s }
        on(82)
        let tl = TimberlineStatus.from(states: st, dashboard: ["timberlineDiesel": 82, "timberlineBurnerStandby": 117])
        XCTAssertEqual(tl?.mode, "Diesel"); XCTAssertNil(tl?.activity)
        on(117)
        let tl2 = TimberlineStatus.from(states: st, dashboard: ["timberlineDiesel": 82, "timberlineBurnerStandby": 117])
        XCTAssertNil(tl2?.activity)
        XCTAssertNil(TimberlineStatus.from(states: [117: st[117]!], dashboard: ["timberlineBurnerStandby": 117]))
    }
}
