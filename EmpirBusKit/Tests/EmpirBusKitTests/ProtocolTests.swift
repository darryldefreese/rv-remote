import XCTest
@testable import EmpirBusKit

final class ProtocolTests: XCTestCase {
    func testFrameRoundTripAndExtraData() throws {
        let f = try FrameCodec.decode(#"{"data":[],"messagecmd":6,"messagetype":48,"size":0,"extradata":{"hasWifi":false}}"#)
        XCTAssertEqual(f, Frame(messageType: 48, messageCmd: 6, size: 0, data: []))
        let t = FrameCodec.encode(Commands.heartbeatAck())
        XCTAssertEqual(t, #"{"messagetype":128,"messagecmd":0,"size":1,"data":[0]}"#)
        XCTAssertEqual(try FrameCodec.decode(t), Commands.heartbeatAck())
        XCTAssertThrowsError(try FrameCodec.decode("[1,2]"))
        XCTAssertThrowsError(try FrameCodec.decode(#"{"messagecmd":1}"#))
    }

    /// Byte-exact against frames the Garmin browser client sent (EuraMobil HARs).
    func testCommandsMatchBrowserCaptures() {
        XCTAssertEqual(FrameCodec.encode(Commands.toggle(101, on: true)), #"{"messagetype":17,"messagecmd":0,"size":3,"data":[101,0,3]}"#)
        XCTAssertEqual(FrameCodec.encode(Commands.toggle(101, on: false)), #"{"messagetype":17,"messagecmd":0,"size":3,"data":[101,0,5]}"#)
        XCTAssertEqual(FrameCodec.encode(Commands.momentary(107, pressed: true)), #"{"messagetype":17,"messagecmd":1,"size":3,"data":[107,0,1]}"#)
        XCTAssertEqual(FrameCodec.encode(Commands.momentary(107, pressed: false)), #"{"messagetype":17,"messagecmd":1,"size":3,"data":[107,0,0]}"#)
        XCTAssertEqual(FrameCodec.encode(Commands.subscribeN2K()), #"{"messagetype":96,"messagecmd":1,"size":2,"data":[0,0]}"#)
        XCTAssertEqual(FrameCodec.encode(Commands.systemRequest()), #"{"messagetype":49,"messagecmd":1,"size":3,"data":[0,0,0]}"#)
        // Dimmer: source-confirmed layout, 16-bit LE level
        XCTAssertEqual(Commands.dim(300, level: 750).data, [44, 1, 0, 238, 2])
        XCTAssertEqual(Commands.dim(5, level: 5000).data, [5, 0, 0, 232, 3]) // clamped to 1000
        XCTAssertEqual(Commands.dim(5, level: -3).data, [5, 0, 0, 0, 0])
    }

    func testSubscribeMatchesBrowserBootstrap() {
        // First 6 ids of the EuraMobil browser bootstrap + one id > 255 (294 = [38,1])
        let f = Commands.subscribe(ids: [1, 4, 5, 6, 7, 294])
        XCTAssertEqual(f.messageType, 96); XCTAssertEqual(f.messageCmd, 0)
        XCTAssertEqual(f.data, [6, 0, 1, 0, 4, 0, 5, 0, 6, 0, 7, 0, 38, 1])
        XCTAssertEqual(f.size, 14)
        // Full Grech list: 298 ids -> 2 + 596 bytes
        XCTAssertEqual(Commands.subscribe(ids: Array(1...298)).size, 598)
    }

    func testStatusDecoding() {
        let tog = StatusDecoder.decode(Frame(16, 0, [45, 0, 1]))!
        XCTAssertEqual(tog.id, 45); XCTAssertEqual(tog.family, .toggle); XCTAssertTrue(tog.flags.on)
        let err = StatusDecoder.decode(Frame(16, 1, [2, 1, 0x8B]))!
        XCTAssertEqual(err.id, 258); XCTAssertTrue(err.flags.on); XCTAssertTrue(err.flags.error1)
        XCTAssertTrue(err.flags.error2); XCTAssertTrue(err.flags.unavailable)
        let dim = StatusDecoder.decode(Frame(16, 3, [5, 0, 1, 0xF4, 0x01]))!
        XCTAssertEqual(dim.dimLevel, 500)
        // scalar: 294150 mK = 21.0 C
        let mk: Int32 = 294_150
        let b = withUnsafeBytes(of: mk.littleEndian) { Array($0).map(Int.init) }
        let sc = StatusDecoder.decode(Frame(16, 5, [94, 0, 0, 22] + b))!
        XCTAssertEqual(sc.valueType, 22); XCTAssertEqual(sc.rawValue, 294_150)
        XCTAssertEqual(ValueFormatter.format(raw: 294_150, type: 22), "69.8 °F")
        XCTAssertEqual(ValueFormatter.format(raw: 294_150, type: 22, temperature: .celsius), "21.0 °C")
        // negative current
        let neg: Int32 = -12_345
        let nb = withUnsafeBytes(of: neg.littleEndian) { Array($0).map(Int.init) }
        XCTAssertEqual(StatusDecoder.decode(Frame(16, 5, [101, 0, 0, 6] + nb))!.rawValue, -12_345)
        XCTAssertEqual(ValueFormatter.format(raw: -12_345, type: 6), "-12.3 A")
        XCTAssertEqual(ValueFormatter.format(raw: 87_500, type: 14), "88 %")
        XCTAssertEqual(ValueFormatter.format(raw: 13_280, type: 27), "13.28 V")
        // malformed
        XCTAssertNil(StatusDecoder.decode(Frame(16, 5, [1, 0, 0, 22, 1])))
        XCTAssertNil(StatusDecoder.decode(Frame(16, 3, [1, 0, 1])))
        XCTAssertNil(StatusDecoder.decode(Frame(16, 0, [1, 0])))
        XCTAssertNil(StatusDecoder.decode(Frame(32, 64, [2, 22, 1, 25])))
    }

    func testRealEuraMobilFramesDecode() throws {
        let url = Bundle.module.url(forResource: "euramobil-rx-sample", withExtension: "json", subdirectory: "Fixtures")!
        let texts = try JSONDecoder().decode([String].self, from: Data(contentsOf: url))
        var statuses = 0
        for t in texts {
            let f = try FrameCodec.decode(t)
            XCTAssertEqual(f.size, f.data.count, t)
            if f.messageType == 16 {
                XCTAssertNotNil(StatusDecoder.decode(f), t); statuses += 1
            }
        }
        XCTAssertGreaterThan(statuses, 20)
    }

    func testChannelStateApply() {
        var s = ChannelState(id: 5)
        s.apply(StatusDecoder.decode(Frame(16, 3, [5, 0, 1, 0xE8, 0x03]))!)
        XCTAssertEqual(s.on, true); XCTAssertEqual(s.dimLevel, 1000); XCTAssertEqual(s.family, .dimmer)
        s.apply(StatusDecoder.decode(Frame(16, 3, [5, 0, 0x80, 0, 0]))!)
        XCTAssertEqual(s.on, false); XCTAssertTrue(s.unavailable)
    }
}

final class ConvertedValueTests: XCTestCase {
    func testInteriorTemperatureChannel94() {
        // Interior Temp Sensor: channelType 5, dataItemFormatType 22 (milli-Kelvin)
        var s = ChannelState(id: 94)
        let raw: Int32 = 295_372   // 22.222 C = 72.0 F
        let b = withUnsafeBytes(of: raw.littleEndian) { Array($0).map(Int.init) }
        s.apply(StatusDecoder.decode(Frame(16, 5, [94, 0, 0, 22] + b))!)
        XCTAssertEqual(s.converted(fallbackType: 22)!, 22.222, accuracy: 0.001)
        XCTAssertEqual(s.formatted(fallbackType: 22), "72.0 °F")
        XCTAssertTrue(s.hasKnownUnit(fallbackType: 22))
        // setpoint channel 71 is format 0: shown raw until a capture tells us its scaling
        var sp = ChannelState(id: 71)
        sp.apply(StatusDecoder.decode(Frame(16, 5, [71, 0, 0, 0, 68, 0, 0, 0]))!)
        XCTAssertNil(sp.converted(fallbackType: 0)); XCTAssertEqual(sp.formatted(fallbackType: 0), "68")
        XCTAssertFalse(sp.hasKnownUnit(fallbackType: 0))
    }

    /// Nov 30 capture: data [237,0,0,6,152,58,0,0] is 15000 mA (type 6) = 15 A.
    func testShoreCurrentLimitFromCapture() {
        let data = [237, 0, 0, 6, 152, 58, 0, 0]
        let u = StatusDecoder.decode(Frame(16, 5, data))!
        XCTAssertEqual(u.id, 237)
        XCTAssertEqual(u.family, .scalar)
        XCTAssertEqual(u.valueType, 6)
        XCTAssertEqual(u.rawValue, 15_000)
        XCTAssertEqual(ValueFormatter.value(raw: 15_000, type: 6), 15)
        // Systems page uses the type-6 formatter ("15.0 A"); the Home card drops the trailing .0.
        XCTAssertEqual(ValueFormatter.format(raw: 15_000, type: 6), "15.0 A")
        XCTAssertEqual(ShorePowerDisplay.line(voltage: 123, limitAmps: 15), "123 V · 15 A limit")
        XCTAssertEqual(ShorePowerDisplay.line(voltage: 123.4, limitAmps: 15), "123 V · 15 A limit")
        XCTAssertEqual(ShorePowerDisplay.line(voltage: 123, limitAmps: nil), "123 V")
        XCTAssertEqual(ShorePowerDisplay.line(voltage: 50, limitAmps: 15), "Unplugged")
        XCTAssertEqual(ShorePowerDisplay.line(voltage: nil, limitAmps: 15), "—")
        XCTAssertEqual(ShorePowerDisplay.status(convertedVoltage: 123), .connected)
        XCTAssertEqual(ShorePowerDisplay.status(convertedVoltage: 0), .disconnected)
        XCTAssertEqual(ShorePowerDisplay.status(convertedVoltage: nil), .unknown)
        XCTAssertEqual(ShorePowerDisplay.atsVoltageChannel, 251)
        XCTAssertEqual(ShorePowerDisplay.acInputVoltageChannel, 231)
        XCTAssertEqual(ShorePowerDisplay.shoreFlagChannel, 245)
    }

    /// Off shore the Garmin marks 251 unavailable, so the Home Shore row uses AC Input 231
    /// and Shore flag 245, matching the Pi logger fallback order.
    func testShoreFallbackWhenATSVoltageUnavailable() {
        XCTAssertEqual(ShorePowerDisplay.status(convertedVoltage: nil, atsUnavailable: true, shoreFlagOn: false), .disconnected)
        XCTAssertEqual(ShorePowerDisplay.line(voltage: nil, limitAmps: nil, atsUnavailable: true, shoreFlagOn: false), "Unplugged")

        XCTAssertEqual(ShorePowerDisplay.status(convertedVoltage: nil, atsUnavailable: true, acInputVoltage: 0), .disconnected)
        XCTAssertEqual(ShorePowerDisplay.line(voltage: nil, limitAmps: 15, atsUnavailable: true, acInputVoltage: 0), "Unplugged")

        XCTAssertEqual(ShorePowerDisplay.status(convertedVoltage: nil, atsUnavailable: true, acInputVoltage: 123, shoreFlagOn: true), .connected)
        XCTAssertEqual(ShorePowerDisplay.line(voltage: nil, limitAmps: 15, atsUnavailable: true, acInputVoltage: 123, shoreFlagOn: true),
                       "123 V · 15 A limit")
        XCTAssertEqual(ShorePowerDisplay.status(convertedVoltage: nil, atsUnavailable: true, shoreFlagOn: true), .connected)
        XCTAssertEqual(ShorePowerDisplay.line(voltage: nil, limitAmps: nil, atsUnavailable: true, acInputVoltage: 119.8, shoreFlagOn: true),
                       "120 V")

        XCTAssertEqual(ShorePowerDisplay.status(convertedVoltage: nil, atsUnavailable: true), .unknown)
        XCTAssertEqual(ShorePowerDisplay.line(voltage: nil, limitAmps: 15, atsUnavailable: true), "—")
        XCTAssertEqual(ShorePowerDisplay.line(voltage: nil, limitAmps: nil), "—")
    }

}
