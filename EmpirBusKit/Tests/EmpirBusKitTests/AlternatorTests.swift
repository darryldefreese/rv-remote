import XCTest
@testable import EmpirBusKit

final class AlternatorTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 1_700_000_000)

    func scalar(id: Int, type: Int, raw: Int32, flags: Int = 0) -> ChannelState {
        var s = ChannelState(id: id)
        let bytes = withUnsafeBytes(of: raw.littleEndian) { $0.map { Int($0) } }
        s.apply(
            StatusDecoder.decode(Frame(16, 5, [id & 0xFF, id >> 8, flags, type] + bytes))!,
            at: t0
        )
        return s
    }

    func testEngineRPMScalesByThousandFromLiveIdleCapture() {
        // Live engine-on capture: raw 716250–729875 = 716–730 rpm at idle.
        XCTAssertEqual(AlternatorSnapshot.engineRPM(raw: 716_250, unavailable: false)!, 716.25, accuracy: 0.001)
        XCTAssertEqual(AlternatorSnapshot.engineRPM(raw: 729_875, unavailable: false)!, 729.875, accuracy: 0.001)
        XCTAssertEqual(AlternatorSnapshot.formatRPM(716.25), "716 rpm")
        XCTAssertEqual(AlternatorSnapshot.formatRPM(729.875), "730 rpm")
        XCTAssertEqual(AlternatorSnapshot.formatRPM(720), "720 rpm")
        XCTAssertEqual(ValueFormatter.value(raw: 720_000, type: 19)!, 720, accuracy: 0.001)
        XCTAssertEqual(ValueFormatter.format(raw: 720_000, type: 19), "720 rpm")
        XCTAssertEqual(ValueFormatter.format(raw: 716_250, type: 19), "716 rpm")
    }

    func testEngineRPMZeroOrUnavailableIsNotRunning() {
        XCTAssertEqual(AlternatorSnapshot.engineRPM(raw: 0, unavailable: false), 0)
        XCTAssertNil(AlternatorSnapshot.engineRPM(raw: 720_000, unavailable: true))
        XCTAssertNil(AlternatorSnapshot.engineRPM(raw: nil, unavailable: false))
        XCTAssertNil(AlternatorSnapshot.engineRPM(raw: -1_000, unavailable: false))
        // A value that was not divided by 1000 (720000 rpm) is rejected as implausible.
        XCTAssertNil(AlternatorSnapshot.filteredRPM(720_000))
        XCTAssertEqual(AlternatorSnapshot.formatRPM(nil), "—")
        XCTAssertEqual(AlternatorSnapshot.formatRPM(0), "0 rpm")
    }

    func testEngineRPMFromChannelStateHonoursUnavailableBit() {
        let live = scalar(id: 104, type: 19, raw: 720_000)
        XCTAssertEqual(AlternatorSnapshot.engineRPM(from: live, now: t0)!, 720, accuracy: 0.001)
        XCTAssertEqual(live.formatted(fallbackType: 19), "720 rpm")
        XCTAssertTrue(live.hasKnownUnit(fallbackType: 19))

        let off = scalar(id: 104, type: 19, raw: 0)
        XCTAssertEqual(AlternatorSnapshot.engineRPM(from: off, now: t0), 0)

        let missing = scalar(id: 104, type: 19, raw: 720_000, flags: 0x80)
        XCTAssertNil(AlternatorSnapshot.engineRPM(from: missing, now: t0))
    }

    func testPlaceholderChargeChannelsAreRejected() {
        // Channels 105 / 106 stayed at 1059.9 A / 2634.2 V even while charging.
        XCTAssertTrue(AlternatorSnapshot.isPlaceholderChargeCurrent(1059.9))
        XCTAssertTrue(AlternatorSnapshot.isPlaceholderChargeVoltage(2634.2))
        XCTAssertNil(AlternatorSnapshot.trustedRegulatorCharge(currentA: 1059.9, voltageV: 2634.2))
        XCTAssertNil(AlternatorSnapshot.trustedRegulatorCharge(currentA: 40, voltageV: 53.6))
        XCTAssertNil(AlternatorSnapshot.filteredHouseCurrent(1059.9))
        XCTAssertNil(AlternatorSnapshot.filteredHouseVoltage(2634.2))
        XCTAssertEqual(AlternatorSnapshot.formatCurrent(1059.9), "—")
        XCTAssertEqual(AlternatorSnapshot.untrustedChargeCurrentChannel, 105)
        XCTAssertEqual(AlternatorSnapshot.untrustedChargeVoltageChannel, 106)
    }

    func testHouseBatteryCaptureValuesAreKept() {
        XCTAssertEqual(AlternatorSnapshot.filteredHouseCurrent(37.5)!, 37.5, accuracy: 0.001)
        XCTAssertEqual(AlternatorSnapshot.filteredHouseCurrent(44.6)!, 44.6, accuracy: 0.001)
        XCTAssertEqual(AlternatorSnapshot.filteredHouseVoltage(53.6)!, 53.6, accuracy: 0.001)
        XCTAssertEqual(AlternatorSnapshot.formatCurrent(37.5), "+37.5 A")
        XCTAssertEqual(AlternatorSnapshot.formatCurrent(-12.3), "-12.3 A")
        let watts = AlternatorSnapshot.netHousePowerW(voltage: 53.6, current: 37.5, reportedPowerW: nil)!
        XCTAssertEqual(watts, 2010, accuracy: 0.1)
        XCTAssertEqual(AlternatorSnapshot.formatPower(watts), "+2,010 W")
        let high = AlternatorSnapshot.netHousePowerW(voltage: 53.6, current: 44.6, reportedPowerW: nil)!
        XCTAssertEqual(high, 2390.56, accuracy: 0.1)
        XCTAssertEqual(AlternatorSnapshot.formatPower(high), "+2,391 W")
        XCTAssertEqual(AlternatorSnapshot.formatPower(850), "+850 W")
        XCTAssertEqual(AlternatorSnapshot.formatPower(-420), "-420 W")
    }

    func testFormatPowerChargingDischargingZeroAndMissing() {
        XCTAssertEqual(AlternatorSnapshot.formatPower(250), "+250 W")
        XCTAssertEqual(AlternatorSnapshot.formatPower(1240), "+1,240 W")
        XCTAssertEqual(AlternatorSnapshot.formatPower(-111), "-111 W")
        XCTAssertEqual(AlternatorSnapshot.formatPower(0), "0 W")
        XCTAssertEqual(AlternatorSnapshot.formatPower(0.4), "0 W")
        XCTAssertEqual(AlternatorSnapshot.formatPower(-0.4), "0 W")
        XCTAssertEqual(AlternatorSnapshot.formatPower(nil), "—")
        XCTAssertEqual(AlternatorSnapshot.formatPower(.nan), "—")
        XCTAssertEqual(AlternatorSnapshot.formatPower(.infinity), "—")
        XCTAssertEqual(AlternatorSnapshot.formatPower(25_000), "+25,000 W")
        XCTAssertEqual(AlternatorSnapshot.formatPower(-12_345), "-12,345 W")
    }

    func testNetHousePowerMissingVoltageOrCurrentFallsBackOrNil() {
        XCTAssertNil(AlternatorSnapshot.netHousePowerW(voltage: nil, current: -2.1, reportedPowerW: nil))
        XCTAssertNil(AlternatorSnapshot.netHousePowerW(voltage: 53.6, current: nil, reportedPowerW: nil))
        XCTAssertNil(AlternatorSnapshot.netHousePowerW(voltage: nil, current: nil, reportedPowerW: nil))
        XCTAssertEqual(
            AlternatorSnapshot.netHousePowerW(voltage: 53.2, current: -2.086, reportedPowerW: nil)!,
            -110.9752,
            accuracy: 0.001
        )
        XCTAssertEqual(AlternatorSnapshot.formatPower(-110.9752), "-111 W")
        // Channel 225 is used only when V or I is missing.
        XCTAssertEqual(AlternatorSnapshot.netHousePowerW(voltage: nil, current: -2.1, reportedPowerW: -111), -111)
        XCTAssertEqual(AlternatorSnapshot.formatPower(
            AlternatorSnapshot.netHousePowerW(voltage: 53.6, current: 0, reportedPowerW: 12)
        ), "0 W")
    }

    func testStatusChargingWhenOffShoreAndNetCurrentPositive() {
        let snap = AlternatorSnapshot.assemble(
            rpm: 720,
            houseVoltage: 53.6,
            houseCurrent: 37.5,
            reportedPowerW: 2010,
            shorePresent: false
        )
        XCTAssertEqual(snap.state, .charging)
        XCTAssertEqual(snap.statusLabel, "Charging")
        XCTAssertEqual(snap.flow, .charge)
        XCTAssertEqual(snap.flowLabel, "Net charge")
        XCTAssertEqual(snap.rpmText, "720 rpm")
        XCTAssertEqual(snap.currentText, "+37.5 A")
        XCTAssertEqual(snap.powerText, "+2,010 W")
        XCTAssertTrue(snap.engineRunning)
        XCTAssertEqual(snap.detailCaption, "House battery net")
    }

    func testStatusRunningWhenShoreAlsoConnected() {
        let snap = AlternatorSnapshot.assemble(
            rpm: 720,
            houseVoltage: 53.6,
            houseCurrent: 40,
            reportedPowerW: nil,
            shorePresent: true
        )
        XCTAssertEqual(snap.state, .running)
        XCTAssertEqual(snap.statusLabel, "Running")
        XCTAssertEqual(snap.detailCaption, "Engine running · Shore connected")
        XCTAssertEqual(snap.flow, .charge)
    }

    func testStatusRunningWhenEngineOnButNotNetCharging() {
        XCTAssertEqual(
            AlternatorSnapshot.runState(rpm: 720, houseCurrent: -8, shorePresent: false),
            .running
        )
        XCTAssertEqual(
            AlternatorSnapshot.runState(rpm: 720, houseCurrent: nil, shorePresent: false),
            .running
        )
        let draw = AlternatorSnapshot.assemble(
            rpm: 800,
            houseVoltage: 53.2,
            houseCurrent: -8.1,
            reportedPowerW: nil,
            shorePresent: false
        )
        XCTAssertEqual(draw.flow, .draw)
        XCTAssertEqual(draw.flowLabel, "Net draw")
        XCTAssertEqual(draw.currentText, "-8.1 A")
        XCTAssertTrue(draw.powerText.hasPrefix("-"))
    }

    func testStatusEngineOffAndStandby() {
        XCTAssertEqual(AlternatorSnapshot.runState(rpm: 0, houseCurrent: 2, shorePresent: false), .engineOff)
        XCTAssertEqual(AlternatorSnapshot.runState(rpm: nil, houseCurrent: 40, shorePresent: false), .standby)
        let off = AlternatorSnapshot.assemble(
            rpm: 0, houseVoltage: 53.4, houseCurrent: -1.2, reportedPowerW: nil, shorePresent: false
        )
        XCTAssertEqual(off.statusLabel, "Engine Off")
        XCTAssertFalse(off.engineRunning)
        XCTAssertNil(off.detailCaption)
        let standby = AlternatorSnapshot.assemble(
            rpm: nil, houseVoltage: 53.4, houseCurrent: 0, reportedPowerW: nil, shorePresent: true
        )
        XCTAssertEqual(standby.statusLabel, "Standby")
        XCTAssertEqual(standby.rpmText, "—")
    }

    func testSnapshotFromGarminStatesIgnoresRegulatorPlaceholders() {
        var states: [Int: ChannelState] = [:]
        states[104] = scalar(id: 104, type: 19, raw: 716_250)
        states[105] = scalar(id: 105, type: 6, raw: 1_059_900)   // 1059.9 A placeholder
        states[106] = scalar(id: 106, type: 27, raw: 2_634_200)  // 2634.2 V placeholder
        states[218] = scalar(id: 218, type: 27, raw: 53_600)
        states[219] = scalar(id: 219, type: 6, raw: 37_500)
        states[225] = scalar(id: 225, type: 0, raw: 2_010_000)

        let snap = AlternatorSnapshot.from(
            states: states,
            dashboard: [
                "engineRPM": 104,
                "batteryVoltage": 218,
                "batteryCurrent": 219,
                "batteryPower": 225,
            ],
            shorePresent: false,
            now: t0
        )
        XCTAssertEqual(snap.state, .charging)
        XCTAssertEqual(snap.rpmText, "716 rpm")
        XCTAssertEqual(snap.houseVoltage!, 53.6, accuracy: 0.001)
        XCTAssertEqual(snap.houseCurrent!, 37.5, accuracy: 0.001)
        XCTAssertEqual(snap.housePowerW!, 2010, accuracy: 0.5)
        XCTAssertNotEqual(snap.houseCurrent, 1059.9)
        XCTAssertNotEqual(snap.houseVoltage, 2634.2)
    }

    func testPowerFallsBackToChannel225WhenCurrentMissing() {
        let watts = AlternatorSnapshot.netHousePowerW(voltage: 53.6, current: nil, reportedPowerW: 2100)
        XCTAssertEqual(watts, 2100)
        XCTAssertNil(AlternatorSnapshot.netHousePowerW(voltage: nil, current: 40, reportedPowerW: nil))
    }
}
