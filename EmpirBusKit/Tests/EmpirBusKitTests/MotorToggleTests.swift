import XCTest
@testable import EmpirBusKit

final class MotorToggleTests: XCTestCase {
    let awning = [34, 35]

    func state(_ id: Int, on: Bool) -> ChannelState {
        var s = ChannelState(id: id)
        s.apply(StatusDecoder.decode(Frame(16, 0, [id, 0, on ? 1 : 0]))!)
        return s
    }

    func testTapWhenStoppedStartsTappedDirection() {
        let states = [34: state(34, on: false), 35: state(35, on: false)]
        XCTAssertEqual(MotorToggle.action(tapped: 34, group: awning, states: states), .start(34))
        XCTAssertEqual(MotorToggle.action(tapped: 35, group: awning, states: states), .start(35))
        XCTAssertEqual(MotorToggle.Action.start(34).frame, Commands.toggle(34, on: true))
        XCTAssertEqual(FrameCodec.encode(MotorToggle.Action.start(34).frame), #"{"messagetype":17,"messagecmd":0,"size":3,"data":[34,0,3]}"#)
        XCTAssertTrue(MotorToggle.Action.start(34).needsConfirmation(family: .toggle))   // awning asks first
    }

    func testTapWhileRunningStops() {
        let states = [34: state(34, on: true), 35: state(35, on: false)]
        XCTAssertEqual(MotorToggle.action(tapped: 34, group: awning, states: states), .stop(34))
        XCTAssertEqual(FrameCodec.encode(MotorToggle.Action.stop(34).frame), #"{"messagetype":17,"messagecmd":0,"size":3,"data":[34,0,5]}"#)
        XCTAssertFalse(MotorToggle.Action.stop(34).needsConfirmation(family: .toggle))
    }

    func testTapOppositeDirectionWhileRunningStopsInsteadOfReversing() {
        let states = [34: state(34, on: false), 35: state(35, on: true)]
        XCTAssertEqual(MotorToggle.action(tapped: 34, group: awning, states: states), .stop(35))
    }

    func testUnknownStateTreatedAsStopped() {
        XCTAssertEqual(MotorToggle.action(tapped: 35, group: awning, states: [:]), .start(35))
        XCTAssertNil(MotorToggle.runningChannel(in: awning, states: [:]))
    }

    func testEndOfTravelStatusClearsRunning() {
        var states = [34: state(34, on: true)]
        XCTAssertEqual(MotorToggle.runningChannel(in: awning, states: states), 34)
        states[34]!.apply(StatusDecoder.decode(Frame(16, 0, [34, 0, 0]))!)   // controller stopped it
        XCTAssertNil(MotorToggle.runningChannel(in: awning, states: states))
        XCTAssertEqual(MotorToggle.action(tapped: 34, group: awning, states: states), .start(34))
    }
}

/// Blinds (momentary pairs) and tap-again-to-stop. Nothing moved during the
/// 2026-11-30 capture, so "moving" detection covers both on-while-moving and blinking.
final class ShadeAndStopTests: XCTestCase {
    let shade = [111, 112]
    let awning = [34, 35]
    let t0 = Date(timeIntervalSince1970: 1_000_000)

    func momentary(_ id: Int, on: Bool) -> StatusUpdate { StatusDecoder.decode(Frame(16, 1, [id, 0, on ? 1 : 0]))! }

    func testMomentaryStartAndStopAreBothATapOfTheSameDirection() {
        let start = MotorToggle.action(tapped: 112, group: shade, states: [:], now: t0)
        XCTAssertEqual(start, .start(112))
        XCTAssertEqual(start.frames(family: .momentary), [Commands.momentary(112, pressed: true), Commands.momentary(112, pressed: false)])
        // status never shows movement, but this app started 112: tapping 112 again stops it
        let again = MotorToggle.action(tapped: 112, group: shade, states: [:], lastStarted: 112, now: t0)
        XCTAssertEqual(again, .stop(112))
        XCTAssertFalse(again.needsConfirmation(family: .momentary))
        XCTAssertEqual(again.frames(family: .momentary).count, 2)
        // the other direction after a remembered start is a new start (sent at once for blinds)
        XCTAssertEqual(MotorToggle.action(tapped: 111, group: shade, states: [:], lastStarted: 112, now: t0), .start(111))
    }

    func testBlinkingStatusCountsAsMoving() {
        var s = ChannelState(id: 56)
        s.apply(momentary(56, on: false), at: t0)
        XCTAssertNil(s.onChangedAt)                                  // first report is not a change
        s.apply(momentary(56, on: true), at: t0 + 0.3)
        s.apply(momentary(56, on: false), at: t0 + 0.6)
        XCTAssertEqual(s.onChangedAt, t0 + 0.6)
        XCTAssertTrue(MotorToggle.isMoving(s, now: t0 + 1.0))
        XCTAssertFalse(MotorToggle.isMoving(s, now: t0 + 3.0))      // stopped blinking
        XCTAssertEqual(MotorToggle.runningChannel(in: [56, 57], states: [56: s], now: t0 + 1.0), 56)
    }

    /// No Stop button: tapping the moving direction again is the only stop.
    func testTapAgainIsTheStop() {
        // awning started from the app: tapping Extend again sends OFF to 34 only (not both)
        let awningStop = MotorToggle.action(tapped: 34, group: awning, states: [:], lastStarted: 34)
        XCTAssertEqual(awningStop, .stop(34))
        XCTAssertEqual(awningStop.frames(family: .toggle), [Commands.toggle(34, on: false)])
        XCTAssertFalse(awningStop.needsConfirmation(family: .toggle))
        // blind started from the app: tapping Down again re-taps Down
        let blindStop = MotorToggle.action(tapped: 112, group: shade, states: [:], lastStarted: 112)
        XCTAssertEqual(blindStop, .stop(112))
        XCTAssertEqual(blindStop.frames(family: .momentary), [Commands.momentary(112, pressed: true), Commands.momentary(112, pressed: false)])
        // status shows Down running: tapping Down stops it; tapping Up also stops (never reverses)
        var s = ChannelState(id: 112); s.apply(momentary(112, on: true))
        XCTAssertEqual(MotorToggle.action(tapped: 112, group: shade, states: [112: s]), .stop(112))
        XCTAssertEqual(MotorToggle.action(tapped: 111, group: shade, states: [112: s]), .stop(112))
        // nothing known: a tap is a start
        XCTAssertEqual(MotorToggle.action(tapped: 112, group: shade, states: [:]), .start(112))
    }
}

/// Values taken verbatim from the probe capture (2026-11-30).
final class CaptureUnitsTests: XCTestCase {
    func scalar(_ id: Int, type: Int, raw: Int32, flags: Int = 0) -> ChannelState {
        var s = ChannelState(id: id)
        s.apply(StatusDecoder.decode(Frame(16, 5, [id & 0xFF, id >> 8, flags, type] + withUnsafeBytes(of: raw.littleEndian) { $0.map { Int($0) } }))!)
        return s
    }

    func testInteriorTemperature() {
        XCTAssertEqual(scalar(94, type: 22, raw: 291866).formatted(fallbackType: 22), "65.7 °F")
        XCTAssertEqual(scalar(94, type: 22, raw: 291866).formatted(fallbackType: 22, temperature: .celsius), "18.7 °C")
    }

    func testWaterHeaterPlaceholderIsNoReading() {
        XCTAssertNil(scalar(114, type: 22, raw: 3732).converted(fallbackType: 22))
        XCTAssertEqual(scalar(114, type: 22, raw: 3732).formatted(fallbackType: 22), "—")
    }

    func testDurations() {
        // Nov 30 capture: 227 (type 23) 818400000 ms = 226 (type 24) 818400 s = 9d 11h 20m
        XCTAssertEqual(ValueFormatter.format(raw: 818_400_000, type: 23), "9d 11h 20m")
        XCTAssertEqual(ValueFormatter.format(raw: 818_400, type: 24), "9d 11h 20m")
        XCTAssertEqual(ValueFormatter.duration(seconds: 2 * 86_400 + 5 * 3_600 + 13 * 60), "2d 5h 13m")
        XCTAssertEqual(ValueFormatter.duration(seconds: 4 * 86_400 + 26 * 60), "4d 26m")
        XCTAssertEqual(ValueFormatter.duration(seconds: 3_600), "1h")
        XCTAssertEqual(ValueFormatter.format(raw: 716_100_000, type: 23), "8d 6h 55m")
        XCTAssertEqual(ValueFormatter.format(raw: 53900, type: 27), "53.90 V")
    }

    func testDurationLessThanAnHour() {
        XCTAssertEqual(ValueFormatter.duration(seconds: 45 * 60), "45m")
        XCTAssertEqual(ValueFormatter.format(raw: 45 * 60 * 1000, type: 23), "45m")
        XCTAssertEqual(ValueFormatter.format(raw: 45 * 60, type: 24), "45m")
        XCTAssertEqual(ValueFormatter.duration(seconds: 59), "1m")  // rounds to nearest minute
    }

    func testDurationZero() {
        XCTAssertEqual(ValueFormatter.duration(seconds: 0), "0m")
        XCTAssertEqual(ValueFormatter.format(raw: 0, type: 23), "0m")
        XCTAssertEqual(ValueFormatter.format(raw: 0, type: 24), "0m")
    }

    func testDurationUnavailable() {
        // When current is ~0 the coach marks 227 unavailable (flag 0x80) and leaves a stale raw value.
        XCTAssertNil(scalar(227, type: 23, raw: 818_400_000, flags: 0x80).formatted(fallbackType: 23))
        XCTAssertEqual(scalar(227, type: 23, raw: 818_400_000, flags: 0x80).formatted(fallbackType: 23) ?? "—", "—")
        XCTAssertEqual(scalar(227, type: 23, raw: 716_100_000, flags: 0).formatted(fallbackType: 23), "8d 6h 55m")
    }

    func testDurationSentinel() {
        XCTAssertEqual(ValueFormatter.duration(seconds: -1), "—")
        XCTAssertEqual(ValueFormatter.duration(seconds: .infinity), "—")
        XCTAssertEqual(ValueFormatter.duration(seconds: .nan), "—")
        XCTAssertEqual(ValueFormatter.format(raw: -1000, type: 23), "—")
        XCTAssertEqual(ValueFormatter.format(raw: -1, type: 24), "—")
    }

    func testProfileUnits() {
        let setpoint = ProfileUnit(scale: 1000, unit: "°F")
        XCTAssertEqual(setpoint.format(raw: 72000), "72 °F")
        XCTAssertEqual(setpoint.format(raw: 72000, temperature: .celsius), "22.2 °C")
        let battTemp = ProfileUnit(scale: 1000, unit: "°C")
        XCTAssertEqual(battTemp.format(raw: 14000), "57 °F")
        let charger = ProfileUnit(scale: 1000, unit: "°C", invalid: [255000])
        XCTAssertEqual(charger.format(raw: 255000), "—")
        XCTAssertEqual(ProfileUnit(scale: 10000, unit: "%").format(raw: 1_000_000), "100 %")
        XCTAssertEqual(ProfileUnit(scale: 1, unit: "Ah").format(raw: 353), "353 Ah")
        XCTAssertEqual(ProfileUnit(scale: 1000, unit: "W").format(raw: 86080), "86 W")
        XCTAssertEqual(ProfileUnit(scale: 1000, unit: "h").format(raw: 227000), "9d 11h")
    }
}

/// Raise/Lower All Blinds = one tap of Master Blinds 111 / 112 (moves every blind at once;
/// confirmed on the coach). Not a fan-out: individual blind commands stop the previous blind.
final class ConfirmationTests: XCTestCase {
    func testOnlyAwningStartsAskFirst() {
        XCTAssertTrue(MotorToggle.Action.start(34).needsConfirmation(family: .toggle))
        XCTAssertTrue(MotorToggle.Action.start(35).needsConfirmation(family: .toggle))
        for id in [111, 112, 36, 37, 109, 110] {                     // master + individual blinds
            XCTAssertFalse(MotorToggle.Action.start(id).needsConfirmation(family: .momentary), "\(id)")
            XCTAssertFalse(MotorToggle.Action.stop(id).needsConfirmation(family: .momentary), "\(id)")
        }
        XCTAssertFalse(MotorToggle.Action.stop(34).needsConfirmation(family: .toggle))
    }
}

final class MasterBlindsTests: XCTestCase {
    let master = [111, 112]

    func testRaiseAllIsOneMomentaryTapOf111() {
        let a = MotorToggle.action(tapped: 111, group: master, states: [:])
        XCTAssertEqual(a, .start(111))
        XCTAssertFalse(a.needsConfirmation(family: .momentary))   // all blinds start without asking
        XCTAssertEqual(a.frames(family: .momentary).map(FrameCodec.encode), [
            #"{"messagetype":17,"messagecmd":1,"size":3,"data":[111,0,1]}"#,
            #"{"messagetype":17,"messagecmd":1,"size":3,"data":[111,0,0]}"#])
        XCTAssertEqual(MotorToggle.action(tapped: 112, group: master, states: [:]), .start(112))
    }

    func testTappingTheSameMasterDirectionAgainStopsAllBlinds() {
        XCTAssertEqual(MotorToggle.action(tapped: 112, group: master, states: [:], lastStarted: 112), .stop(112))
        XCTAssertEqual(MotorToggle.action(tapped: 111, group: master, states: [:], lastStarted: 111), .stop(111))
        XCTAssertFalse(MotorToggle.Action.stop(112).needsConfirmation(family: .momentary))
    }
}
