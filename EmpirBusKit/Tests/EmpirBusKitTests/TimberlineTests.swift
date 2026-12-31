import XCTest
@testable import EmpirBusKit

/// Timberline running state comes from feedback 81–84. Electric / Diesel + Electric
/// stay available when 30 A shore (channel 90) is unavailable.
final class TimberlineTests: XCTestCase {
    let dash: [String: Int] = [
        "timberlineOff": 81, "timberlineDiesel": 82, "timberlineElectric": 83, "timberlineBoth": 84,
        "timberlineBurnerOn": 115, "timberlineElementOn": 116, "timberlineElectricAvailable": 90,
        "timberlineZone1": 87, "timberlineHotWater": 95,
    ]

    func st(_ id: Int, flags: Int) -> ChannelState {
        var s = ChannelState(id: id)
        s.apply(StatusUpdate(id: id, family: .toggle, flags: StatusFlags(byte: flags), valueType: nil, rawValue: nil))
        return s
    }

    func states(_ pairs: [(Int, Int)]) -> [Int: ChannelState] {
        Dictionary(uniqueKeysWithValues: pairs.map { ($0.0, st($0.0, flags: $0.1)) })
    }

    func testElectricModesHaveNoShoreRequiresGate() throws {
        let signals = try JSONDecoder().decode([Signal].self, from: fixture("signal-info"))
        let profile = try JSONDecoder().decode(CoachProfile.self, from: fixture("profile"))
        let items = Catalog.build(signals: signals, profile: profile).flatMap(\.sections).flatMap(\.items)
        XCTAssertNil(items.first { $0.id == 78 }?.requires)
        XCTAssertNil(items.first { $0.id == 79 }?.requires)
        XCTAssertEqual(items.first { $0.id == 78 }?.statusChannel, 83)
        XCTAssertEqual(items.first { $0.id == 79 }?.statusChannel, 84)
        // Turbo still uses requires; Element On/Off may still follow 90.
        XCTAssertEqual(items.first { $0.id == 67 }?.requires, 72)
        var shore90 = ChannelState(id: 90)
        shore90.apply(StatusUpdate(id: 90, family: .toggle, flags: StatusFlags(byte: 0x80), valueType: nil, rawValue: nil))
        var electric = ChannelState(id: 78)
        electric.apply(StatusUpdate(id: 78, family: .toggle, flags: StatusFlags(byte: 0), valueType: nil, rawValue: nil))
        XCTAssertTrue(RowVisibility.isVisible(role: .mode, state: electric))
        XCTAssertFalse(RowVisibility.isVisible(requiredState: shore90, role: .mode, state: electric),
                       "a leftover requires:90 gate would hide Electric while 90 is unavailable")
    }

    func testDieselAndElectricCountsAsRunningWhenShore90Unavailable() {
        // Live coach: tap 79 with 90 unavailable → 84 on, 82 off. App must show running.
        let st = states([(90, 0x80), (84, 1), (82, 0), (83, 0), (81, 0), (79, 1)])
        let tl = TimberlineStatus.from(states: st, dashboard: dash)
        XCTAssertEqual(tl?.mode, "Diesel + Electric")
        XCTAssertEqual(tl?.hint, "Burns diesel until on 30 A")
        XCTAssertEqual(tl?.summary, "Timberline · Diesel + Electric · Burns diesel until on 30 A")
        XCTAssertNotNil(tl)
    }

    func testElectricCountsAsRunningWhenShore90Unavailable() {
        let st = states([(90, 0x80), (83, 1), (82, 0), (84, 0), (81, 0)])
        let tl = TimberlineStatus.from(states: st, dashboard: dash)
        XCTAssertEqual(tl?.mode, "Electric")
        XCTAssertEqual(tl?.hint, "Burns diesel until on 30 A")
    }

    func testModePrecedenceBothThenElectricThenDiesel() {
        let both = states([(90, 0), (84, 1), (83, 1), (82, 1)])
        XCTAssertEqual(TimberlineStatus.from(states: both, dashboard: dash)?.mode, "Diesel + Electric")
        XCTAssertNil(TimberlineStatus.from(states: both, dashboard: dash)?.hint)

        let electric = states([(90, 0), (84, 0), (83, 1), (82, 1)])
        XCTAssertEqual(TimberlineStatus.from(states: electric, dashboard: dash)?.mode, "Electric")

        let diesel = states([(90, 0x80), (84, 0), (83, 0), (82, 1)])
        let tl = TimberlineStatus.from(states: diesel, dashboard: dash)
        XCTAssertEqual(tl?.mode, "Diesel")
        XCTAssertNil(tl?.hint)
    }

    func testCommandChannelsDoNotDecideRunning() {
        // 77–80 can latch; Off feedback 81 on and mode feedback 82–84 off = not running.
        let st = states([(90, 0x80), (77, 1), (78, 1), (79, 1), (80, 1),
                         (81, 1), (82, 0), (83, 0), (84, 0)])
        XCTAssertNil(TimberlineStatus.from(states: st, dashboard: dash))
    }

    func testFeedbackOnBitCountsEvenIfUnavailable() {
        let st = states([(90, 0x80), (84, 0x81)])   // on + unavailable
        XCTAssertEqual(TimberlineStatus.from(states: st, dashboard: dash)?.mode, "Diesel + Electric")
    }

    func testHintOnlyForElectricModesOffShore() {
        let onShore = states([(90, 0), (84, 1)])
        XCTAssertNil(TimberlineStatus.from(states: onShore, dashboard: dash)?.hint)
        let unknown90 = states([(84, 1)])
        XCTAssertNil(TimberlineStatus.from(states: unknown90, dashboard: dash)?.hint)
    }

    func testRVStatusSummaryUsesElectricModeOffShore() throws {
        let url = Bundle.module.url(forResource: "profile", withExtension: "json", subdirectory: "Fixtures")!
        let profile = try JSONDecoder().decode(CoachProfile.self, from: Data(contentsOf: url))
        let st = states([(90, 0x80), (84, 1), (82, 0), (81, 0)])
        let s = RVStatus.from(states: st, profile: profile)
        XCTAssertEqual(s.timberline?.mode, "Diesel + Electric")
        XCTAssertTrue(s.summary().contains("Timberline · Diesel + Electric"))
        XCTAssertFalse(s.summary().contains("Timberline off"))
    }
}
