import XCTest
@testable import EmpirBusKit

/// Visibility for flapping 0x80 bits and charger AC Input rows gated on shore (251).
final class VisibilityTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 1_700_000_000)

    func applyScalar(_ s: inout ChannelState, type: Int, raw: Int32, flags: Int, at: Date) {
        let bytes = withUnsafeBytes(of: raw.littleEndian) { $0.map { Int($0) } }
        let id = s.id
        s.apply(StatusDecoder.decode(Frame(16, 5, [id & 0xFF, id >> 8, flags, type] + bytes))!, at: at)
    }

    func visible(_ state: ChannelState?, role: ChannelRole = .sensor, displayText: String? = nil,
                 required: ChannelState? = nil, now: Date, optionOff: Bool = false,
                 activeWhenAvailable: Bool = false,
                 requiresShore: Bool = false, shorePresent: Bool = false,
                 alwaysVisible: Bool = false) -> Bool {
        RowVisibility.isVisible(
            optionOff: optionOff,
            requiredState: required,
            requiresShore: requiresShore,
            shorePresent: shorePresent,
            alwaysVisible: alwaysVisible,
            activeWhenAvailable: activeWhenAvailable,
            role: role,
            state: state,
            displayText: displayText,
            now: now
        )
    }

    func testNeverAvailableHidesImmediately() {
        var s = ChannelState(id: 90)
        applyScalar(&s, type: 0, raw: 0, flags: 0x80, at: t0)
        XCTAssertTrue(s.unavailable)
        XCTAssertNil(s.lastAvailableAt)
        XCTAssertTrue(s.isEffectivelyUnavailable(now: t0))
        XCTAssertFalse(visible(s, role: .switch, now: t0))
    }

    func testACInputFlapStaysVisibleWithZeroDuringGrace() {
        // 1 s available at 0 V, 1 s unavailable, repeating — the reported off-shore pattern.
        for (id, type, zeroText) in [(231, 27, "0.00 V"), (232, 6, "0.0 A"), (233, 11, "0.0 Hz")] {
            var s = ChannelState(id: id)
            applyScalar(&s, type: type, raw: 0, flags: 0, at: t0)
            XCTAssertEqual(s.formatted(fallbackType: type, now: t0), zeroText)
            XCTAssertTrue(visible(s, displayText: zeroText, now: t0), "\(id) shown while available")

            let t1 = t0.addingTimeInterval(1)
            applyScalar(&s, type: type, raw: 0, flags: 0x80, at: t1)
            XCTAssertTrue(s.unavailable)
            XCTAssertFalse(s.isEffectivelyUnavailable(now: t1))
            XCTAssertFalse(s.isEffectivelyUnavailable(now: t0.addingTimeInterval(2.9)))
            XCTAssertEqual(s.formatted(fallbackType: type, now: t1), zeroText)
            XCTAssertTrue(visible(s, displayText: zeroText, now: t1), "\(id) still shown during grace")
            XCTAssertTrue(visible(s, displayText: zeroText, now: t0.addingTimeInterval(2.9)))

            // Next available pulse 1 s later keeps the row up and resets grace.
            let t2 = t0.addingTimeInterval(2)
            applyScalar(&s, type: type, raw: 0, flags: 0, at: t2)
            XCTAssertFalse(s.unavailable)
            XCTAssertTrue(visible(s, displayText: zeroText, now: t2))

            let t3 = t0.addingTimeInterval(3)
            applyScalar(&s, type: type, raw: 0, flags: 0x80, at: t3)
            // lastAvailableAt is t2 (t0+2), so grace lasts until t0+5
            XCTAssertTrue(visible(s, displayText: zeroText, now: t0.addingTimeInterval(4.9)))
            XCTAssertFalse(s.isEffectivelyUnavailable(now: t0.addingTimeInterval(4.9)))
        }
    }

    func testHidesAfterContinuousUnavailability() {
        var s = ChannelState(id: 231)
        applyScalar(&s, type: 27, raw: 0, flags: 0, at: t0)
        applyScalar(&s, type: 27, raw: 0, flags: 0x80, at: t0.addingTimeInterval(1))
        let tHide = t0.addingTimeInterval(1 + ChannelState.unavailableHideGrace)
        XCTAssertTrue(s.isEffectivelyUnavailable(now: tHide))
        XCTAssertNil(s.formatted(fallbackType: 27, now: tHide))
        XCTAssertFalse(visible(s, displayText: "0.00 V", now: tHide))
    }

    func testBecomesAvailableShowsImmediately() {
        var s = ChannelState(id: 21)
        applyScalar(&s, type: 14, raw: 0, flags: 0x80, at: t0)
        XCTAssertFalse(visible(s, displayText: "0 %", now: t0))
        applyScalar(&s, type: 14, raw: 50_000, flags: 0, at: t0.addingTimeInterval(10))
        XCTAssertEqual(s.formatted(fallbackType: 14, now: t0.addingTimeInterval(10)), "50 %")
        XCTAssertTrue(visible(s, displayText: "50 %", now: t0.addingTimeInterval(10)))
    }

    func testKeepsLastAvailableRawIfUnavailableFrameHasStaleValue() {
        var s = ChannelState(id: 231)
        applyScalar(&s, type: 27, raw: 0, flags: 0, at: t0)
        applyScalar(&s, type: 27, raw: 123_000, flags: 0x80, at: t0.addingTimeInterval(1))
        XCTAssertEqual(s.rawValue, 0)
        XCTAssertEqual(s.formatted(fallbackType: 27, now: t0.addingTimeInterval(1)), "0.00 V")
    }

    func testPlaceholderSensorStillHidden() {
        // Water heater 114 = 3732 mK placeholder; available, but text is "—" so the row hides.
        var s = ChannelState(id: 114)
        applyScalar(&s, type: 22, raw: 3732, flags: 0, at: t0)
        XCTAssertEqual(s.formatted(fallbackType: 22, now: t0), "—")
        XCTAssertFalse(s.unavailable)
        XCTAssertFalse(visible(s, displayText: "—", now: t0))
        XCTAssertTrue(visible(s, displayText: "120.0 °F", now: t0), "a real reading would show")
    }

    func testRequiresUnavailableHidesImmediatelyIfNeverAvailable() {
        var req = ChannelState(id: 90)
        applyScalar(&req, type: 0, raw: 0, flags: 0x80, at: t0)
        var item = ChannelState(id: 83)
        applyScalar(&item, type: 0, raw: 0, flags: 0, at: t0)
        XCTAssertFalse(visible(item, role: .mode, required: req, now: t0))
    }

    func testHomeShoreRowDoesNotFlickerToMissingDuringVoltageFlap() {
        // Home Power card always shows the Shore row. 251 at 0 V is "Unplugged"; a 0x80 flap
        // during grace must not become nil ("—").
        var s = ChannelState(id: 251)
        applyScalar(&s, type: 27, raw: 0, flags: 0, at: t0)
        XCTAssertEqual(s.converted(fallbackType: 27, now: t0), 0)
        XCTAssertEqual(ShorePowerDisplay.line(voltage: s.converted(fallbackType: 27, now: t0), limitAmps: nil), "Unplugged")
        applyScalar(&s, type: 27, raw: 0, flags: 0x80, at: t0.addingTimeInterval(1))
        let v = s.converted(fallbackType: 27, now: t0.addingTimeInterval(1.5))
        XCTAssertEqual(v, 0)
        XCTAssertEqual(ShorePowerDisplay.line(voltage: v, limitAmps: nil), "Unplugged")
        XCTAssertNotEqual(ShorePowerDisplay.line(voltage: v, limitAmps: nil), "—")
        // After the sensor hide grace, converted is nil. Unavailable 251 alone stays unknown
        // unless AC Input 231 or Shore flag 245 agrees that shore is off.
        let later = t0.addingTimeInterval(1 + ChannelState.unavailableHideGrace + 1)
        XCTAssertNil(s.converted(fallbackType: 27, now: later))
        XCTAssertEqual(ShorePowerDisplay.line(voltage: s.converted(fallbackType: 27, now: later),
                                              limitAmps: nil, atsUnavailable: true), "—")
        XCTAssertEqual(ShorePowerDisplay.line(voltage: nil, limitAmps: nil, atsUnavailable: true, shoreFlagOn: false), "Unplugged")
        XCTAssertEqual(ShorePowerDisplay.line(voltage: nil, limitAmps: nil, atsUnavailable: true, acInputVoltage: 0), "Unplugged")
    }


    // MARK: Shore presence and AC Input gating (251)

    func testShorePresenceHysteresis() {
        XCTAssertFalse(ShorePresence.isPresent(voltage: nil, previously: false))
        XCTAssertTrue(ShorePresence.isPresent(voltage: nil, previously: true), "missing sample keeps last decision")
        XCTAssertFalse(ShorePresence.isPresent(voltage: 0, previously: false))
        XCTAssertFalse(ShorePresence.isPresent(voltage: 0, previously: true))
        XCTAssertTrue(ShorePresence.isPresent(voltage: 123, previously: false))
        XCTAssertTrue(ShorePresence.isPresent(voltage: 123, previously: true))
        // between disconnect (30) and connect (60): hold previous
        XCTAssertTrue(ShorePresence.isPresent(voltage: 50, previously: true))
        XCTAssertFalse(ShorePresence.isPresent(voltage: 50, previously: false))
        XCTAssertFalse(ShorePresence.isPresent(voltage: 20, previously: true))
        XCTAssertEqual(ShorePowerDisplay.line(voltage: 123, limitAmps: nil), "123 V")
        XCTAssertEqual(ShorePowerDisplay.line(voltage: 0, limitAmps: nil), "Unplugged")
        // 251 unavailable: fall back to AC Input 231, then Shore flag 245.
        XCTAssertFalse(ShorePresence.isPresent(voltage: nil, previously: true, atsUnavailable: true, acInputVoltage: 0))
        XCTAssertFalse(ShorePresence.isPresent(voltage: nil, previously: true, atsUnavailable: true, shoreFlagOn: false))
        XCTAssertTrue(ShorePresence.isPresent(voltage: nil, previously: false, atsUnavailable: true, acInputVoltage: 123))
        XCTAssertTrue(ShorePresence.isPresent(voltage: nil, previously: false, atsUnavailable: true, shoreFlagOn: true))
        XCTAssertTrue(ShorePresence.isPresent(voltage: nil, previously: true, atsUnavailable: true),
                      "no fallback keeps the last decision")
    }

    func testACInputHiddenWhenUnpluggedDespiteOwnFlagFlap() {
        // Unplugged: 251 is 0 V, shore not present. 231/232/233 may be available at 0
        // or 0x80; the rows must stay hidden (no blink).
        for (id, type, zeroText) in [(231, 27, "0.00 V"), (232, 6, "0.0 A"), (233, 11, "0.0 Hz")] {
            var s = ChannelState(id: id)
            applyScalar(&s, type: type, raw: 0, flags: 0, at: t0)
            XCTAssertFalse(visible(s, displayText: zeroText, now: t0, requiresShore: true, shorePresent: false))
            applyScalar(&s, type: type, raw: 0, flags: 0x80, at: t0.addingTimeInterval(1))
            XCTAssertFalse(visible(s, displayText: zeroText, now: t0.addingTimeInterval(1), requiresShore: true, shorePresent: false))
            applyScalar(&s, type: type, raw: 0, flags: 0, at: t0.addingTimeInterval(4))
            XCTAssertFalse(visible(s, displayText: zeroText, now: t0.addingTimeInterval(4), requiresShore: true, shorePresent: false))
        }
    }

    func testACInputShownWhenPluggedInDespiteOwnUnavailable() {
        // Nov 30 capture: 251 = 123 V, 231 = 123 V / 232 = 2.2–2.6 A / 233 = 60.3 Hz.
        var v = ChannelState(id: 231)
        applyScalar(&v, type: 27, raw: 123_000, flags: 0, at: t0)
        XCTAssertEqual(v.formatted(fallbackType: 27, now: t0), "123.00 V")
        XCTAssertTrue(visible(v, displayText: "123.00 V", now: t0, requiresShore: true, shorePresent: true))
        applyScalar(&v, type: 27, raw: 123_000, flags: 0x80, at: t0.addingTimeInterval(1))
        XCTAssertTrue(visible(v, displayText: "123.00 V", now: t0.addingTimeInterval(1), requiresShore: true, shorePresent: true))
        XCTAssertEqual(v.formatted(fallbackType: 27, now: t0.addingTimeInterval(1)), "123.00 V")

        var a = ChannelState(id: 232)
        applyScalar(&a, type: 6, raw: 2_200, flags: 0, at: t0)
        XCTAssertEqual(a.formatted(fallbackType: 6, now: t0), "2.2 A")
        XCTAssertTrue(visible(a, displayText: "2.2 A", now: t0, requiresShore: true, shorePresent: true))

        var f = ChannelState(id: 233)
        applyScalar(&f, type: 11, raw: 60_300, flags: 0, at: t0)
        XCTAssertEqual(f.formatted(fallbackType: 11, now: t0), "60.3 Hz")
        XCTAssertTrue(visible(f, displayText: "60.3 Hz", now: t0, requiresShore: true, shorePresent: true))
    }

    func testFlapPatternsDoNotBlinkACInput() {
        // (available seconds, unavailable seconds). Includes the build-7 3 s on / 1 s off
        // pattern (~1 s available / ~3 s unavailable) and irregular gaps.
        let patterns: [(String, [(Bool, Double)])] = [
            ("1/1", Array(repeating: [(true, 1), (false, 1)], count: 8).flatMap { $0 }),
            ("1/3", Array(repeating: [(true, 1), (false, 3)], count: 5).flatMap { $0 }),
            ("3/1", Array(repeating: [(true, 3), (false, 1)], count: 5).flatMap { $0 }),
            ("4/1", Array(repeating: [(true, 1), (false, 3)], count: 5).flatMap { $0 }), // ~4 s cycle
            ("irregular", [(true, 0.5), (false, 4), (true, 2), (false, 1.5), (true, 0.2), (false, 8), (true, 1), (false, 3)]),
        ]
        for (name, steps) in patterns {
            var s = ChannelState(id: 231)
            var t = t0
            var shownPlugged: [Bool] = []
            var shownUnplugged: [Bool] = []
            for (available, dur) in steps {
                applyScalar(&s, type: 27, raw: available ? 123_000 : 0, flags: available ? 0 : 0x80, at: t)
                // sample mid-interval and just before the next edge
                for dt in [0.0, max(0, dur - 0.05)] {
                    let now = t.addingTimeInterval(dt)
                    shownPlugged.append(visible(s, displayText: "123.00 V", now: now, requiresShore: true, shorePresent: true))
                    shownUnplugged.append(visible(s, displayText: "0.00 V", now: now, requiresShore: true, shorePresent: false))
                }
                t = t.addingTimeInterval(dur)
            }
            XCTAssertFalse(shownUnplugged.contains(true), "\(name) unplugged must stay hidden")
            XCTAssertFalse(shownPlugged.contains(false), "\(name) plugged must stay visible, got \(shownPlugged)")
        }
    }

    func testCatalogShoreLabelAndACInputRequiresShore() throws {
        let signals = try JSONDecoder().decode([Signal].self, from: fixture("signal-info"))
        let profile = try JSONDecoder().decode(CoachProfile.self, from: fixture("profile"))
        let tabs = Catalog.build(signals: signals, profile: profile)
        let systems = tabs.first { $0.id == "systems" }!
        let items = systems.sections.flatMap(\.items)
        XCTAssertEqual(items.first { $0.id == 245 }?.label, "Shore")
        for id in [231, 232, 233, 241] {
            let item = items.first { $0.id == id }
            XCTAssertEqual(item?.requiresShore, true, "\(id)")
        }
        XCTAssertEqual(items.first { $0.id == 251 }?.requiresShore, false)

        let volt = items.first { $0.id == 205 }!
        let amp = items.first { $0.id == 206 }!
        XCTAssertEqual(volt.label, "Charger Output Voltage")
        XCTAssertEqual(amp.label, "Charger Output Current")
        XCTAssertEqual(volt.unpluggedLabel, "Inverter Draw Voltage")
        XCTAssertEqual(amp.unpluggedLabel, "Inverter Draw Current")
        XCTAssertFalse(volt.requiresShore)
        XCTAssertFalse(amp.requiresShore)

        let climate = tabs.first { $0.id == "climate" }!
        let air = climate.sections.first { $0.name == "Air Conditioner" }!
        let fan = climate.sections.first { $0.name == "A/C Fan" }!
        XCTAssertEqual(air.items.map(\.id), [68, 63, 74, 64, 65, 184, 185])
        XCTAssertEqual(fan.items.map(\.id), [72, 67, 75])
        XCTAssertTrue(air.items.first { $0.id == 184 }?.alwaysVisible == true)
        XCTAssertTrue(air.items.first { $0.id == 185 }?.alwaysVisible == true)
    }

    func testACPassthroughRequiresShore() {
        var s = ChannelState(id: 241)
        applyBits(&s, cmd: 1, flags: 1, at: t0)   // on and available
        XCTAssertFalse(visible(s, role: .indicator, now: t0, requiresShore: true, shorePresent: false))
        XCTAssertTrue(visible(s, role: .indicator, now: t0, requiresShore: true, shorePresent: true))
        applyBits(&s, cmd: 1, flags: 0x80, at: t0.addingTimeInterval(1))
        XCTAssertFalse(visible(s, role: .indicator, now: t0.addingTimeInterval(1), requiresShore: true, shorePresent: false))
        // Same mechanism as 231-233: when shore is present, the row's own 0x80 is ignored.
        XCTAssertTrue(visible(s, role: .indicator, now: t0.addingTimeInterval(1), requiresShore: true, shorePresent: true))
    }

    func testChargerOutputLabelFollowsShoreHysteresis() throws {
        let signals = try JSONDecoder().decode([Signal].self, from: fixture("signal-info"))
        let profile = try JSONDecoder().decode(CoachProfile.self, from: fixture("profile"))
        let items = Catalog.build(signals: signals, profile: profile)
            .first { $0.id == "systems" }!.sections.flatMap(\.items)
        let volt = items.first { $0.id == 205 }!
        let amp = items.first { $0.id == 206 }!
        let other = items.first { $0.id == 207 }!   // Charger Temperature: no unpluggedName

        XCTAssertEqual(volt.displayLabel(shorePresent: true), "Charger Output Voltage")
        XCTAssertEqual(amp.displayLabel(shorePresent: true), "Charger Output Current")
        XCTAssertEqual(volt.displayLabel(shorePresent: false), "Inverter Draw Voltage")
        XCTAssertEqual(amp.displayLabel(shorePresent: false), "Inverter Draw Current")
        XCTAssertEqual(other.displayLabel(shorePresent: true), "Charger Temperature")
        XCTAssertEqual(other.displayLabel(shorePresent: false), "Charger Temperature")

        // Label follows ShorePresence hysteresis on ATS Line 1 Voltage (251):
        // present above 60 V, stays present down through 30 V, drops at 30 V and below.
        // A missing sample keeps the previous decision.
        var shore = false
        func expect(_ voltage: Double?, voltName: String, ampName: String, _ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
            shore = ShorePresence.isPresent(voltage: voltage, previously: shore)
            XCTAssertEqual(volt.displayLabel(shorePresent: shore), voltName, message, file: file, line: line)
            XCTAssertEqual(amp.displayLabel(shorePresent: shore), ampName, message, file: file, line: line)
        }
        expect(0, voltName: "Inverter Draw Voltage", ampName: "Inverter Draw Current")
        expect(50, voltName: "Inverter Draw Voltage", ampName: "Inverter Draw Current", "50 V does not connect from off")
        expect(60, voltName: "Inverter Draw Voltage", ampName: "Inverter Draw Current", "exactly 60 V is not above the connect threshold")
        expect(61, voltName: "Charger Output Voltage", ampName: "Charger Output Current")
        expect(50, voltName: "Charger Output Voltage", ampName: "Charger Output Current", "hysteresis keeps shore present at 50 V")
        expect(30.1, voltName: "Charger Output Voltage", ampName: "Charger Output Current", "still above 30 V disconnect")
        expect(nil, voltName: "Charger Output Voltage", ampName: "Charger Output Current", "missing sample keeps last decision")
        expect(30, voltName: "Inverter Draw Voltage", ampName: "Inverter Draw Current", "30 V is not above disconnect")
        expect(50, voltName: "Inverter Draw Voltage", ampName: "Inverter Draw Current", "50 V does not reconnect")
        expect(123, voltName: "Charger Output Voltage", ampName: "Charger Output Current")
        expect(20, voltName: "Inverter Draw Voltage", ampName: "Inverter Draw Current")
    }

    func testChargerOutputRowsStayVisibleWithoutRequiresShore() {
        var s = ChannelState(id: 205)
        applyScalar(&s, type: 27, raw: 53_000, flags: 0, at: t0)
        XCTAssertTrue(visible(s, displayText: "53.00 V", now: t0, requiresShore: false, shorePresent: false))
        XCTAssertTrue(visible(s, displayText: "53.00 V", now: t0, requiresShore: false, shorePresent: true))
        applyScalar(&s, type: 27, raw: 53_000, flags: 0x80, at: t0.addingTimeInterval(1))
        // Sensor grace still applies; the row is not gated on shore.
        XCTAssertTrue(visible(s, displayText: "53.00 V", now: t0.addingTimeInterval(1), requiresShore: false, shorePresent: false))
        XCTAssertTrue(visible(s, displayText: "53.00 V", now: t0.addingTimeInterval(1), requiresShore: false, shorePresent: true))
    }

    func applyBits(_ s: inout ChannelState, cmd: Int, flags: Int, at: Date) {
        let id = s.id
        s.apply(StatusDecoder.decode(Frame(16, cmd, [id & 0xFF, id >> 8, flags]))!, at: at)
    }

    func testControlHidesInstantlyOnUnavailable() {
        // Swing 75 and Fan Speed 72 must hide as soon as the A/C goes off (0x80),
        // not after the 60 s sensor grace.
        var swing = ChannelState(id: 75)
        applyBits(&swing, cmd: 0, flags: 0, at: t0)
        XCTAssertTrue(visible(swing, role: .switch, now: t0))
        applyBits(&swing, cmd: 0, flags: 0x80, at: t0.addingTimeInterval(1))
        XCTAssertFalse(visible(swing, role: .switch, now: t0.addingTimeInterval(1)))
        XCTAssertFalse(visible(swing, role: .switch, now: t0.addingTimeInterval(1.1)))

        var fan = ChannelState(id: 72)
        applyBits(&fan, cmd: 0, flags: 0, at: t0)
        var turbo = ChannelState(id: 67)
        applyBits(&turbo, cmd: 0, flags: 0, at: t0)
        XCTAssertTrue(visible(turbo, role: .button, required: fan, now: t0))
        applyBits(&fan, cmd: 0, flags: 0x80, at: t0.addingTimeInterval(0.2))
        XCTAssertFalse(visible(turbo, role: .button, required: fan, now: t0.addingTimeInterval(0.2)))
    }

    func testSensorKeepsLastValueWithinGrace() {
        var s = ChannelState(id: 218)
        applyScalar(&s, type: 27, raw: 53_900, flags: 0, at: t0)
        XCTAssertEqual(s.formatted(fallbackType: 27, now: t0), "53.90 V")
        applyScalar(&s, type: 27, raw: 0, flags: 0x80, at: t0.addingTimeInterval(1))
        XCTAssertEqual(s.formatted(fallbackType: 27, now: t0.addingTimeInterval(30)), "53.90 V")
        XCTAssertTrue(visible(s, displayText: "53.90 V", now: t0.addingTimeInterval(30)))
        XCTAssertFalse(s.isEffectivelyUnavailable(now: t0.addingTimeInterval(30), applyGrace: true))
        XCTAssertTrue(s.isEffectivelyUnavailable(now: t0.addingTimeInterval(1 + 60), applyGrace: true))
        XCTAssertFalse(visible(s, displayText: "53.90 V", now: t0.addingTimeInterval(1 + 60)))
    }

    func testFanSpeedLayerSwitchShowsNewSpeedImmediately() {
        let item = CatalogItem(
            id: 72, label: "Fan Speed", role: .cycle, family: .toggle,
            pairedButton: nil, statusChannel: 72, group: nil, symbol: nil, formatType: 0,
            options: [ProfileOption(id: 73, name: "Auto"),
                      ProfileOption(id: 66, name: "Low"),
                      ProfileOption(id: 69, name: "High")]
        )
        var auto = ChannelState(id: 73)
        var low = ChannelState(id: 66)
        var high = ChannelState(id: 69)
        applyBits(&auto, cmd: 0, flags: 0, at: t0)          // available = Auto
        applyBits(&low, cmd: 0, flags: 0x80, at: t0)
        applyBits(&high, cmd: 0, flags: 0x80, at: t0)
        var states = [73: auto, 66: low, 69: high]
        XCTAssertEqual(item.currentOption(in: states)?.name, "Auto")

        // Speed changes: Auto becomes unavailable, Low becomes available at the same instant.
        let t1 = t0.addingTimeInterval(0.3)
        applyBits(&auto, cmd: 0, flags: 0x80, at: t1)
        applyBits(&low, cmd: 0, flags: 0, at: t1)
        states = [73: auto, 66: low, 69: high]
        XCTAssertEqual(item.currentOption(in: states)?.name, "Low")
        XCTAssertEqual(item.currentOption(in: states)?.id, 66)
    }

    func testCallingForCoolAndHeatStayVisibleWhenUnavailable() {
        for id in [184, 185] {
            var s = ChannelState(id: id)
            applyBits(&s, cmd: 1, flags: 1, at: t0)   // on and available
            XCTAssertTrue(visible(s, role: .indicator, now: t0, alwaysVisible: true))
            applyBits(&s, cmd: 1, flags: 0x80, at: t0.addingTimeInterval(1))  // A/C off
            XCTAssertTrue(s.unavailable)
            XCTAssertFalse(s.on == true)
            XCTAssertTrue(visible(s, role: .indicator, now: t0.addingTimeInterval(1), alwaysVisible: true),
                          "\(id) must stay listed when unavailable")
            // not hidden by the usual indicator 0x80 path either
            XCTAssertTrue(visible(s, role: .indicator, now: t0.addingTimeInterval(1), alwaysVisible: true))
        }
    }
}
