import XCTest
@testable import EmpirBusKit

/// Shortcuts plumbing: one-shot session, typed status, command frames, shared motor memory.
final class RemoteTests: XCTestCase {
    func fixtureProfile() throws -> CoachProfile {
        let url = Bundle.module.url(forResource: "profile", withExtension: "json", subdirectory: "Fixtures")!
        return try JSONDecoder().decode(CoachProfile.self, from: Data(contentsOf: url))
    }

    func st(_ id: Int, cmd: Int, flags: Int, extra: [Int] = []) -> ChannelState {
        var s = ChannelState(id: id)
        s.apply(StatusDecoder.decode(Frame(16, cmd, [id & 0xFF, id >> 8, flags] + extra))!)
        return s
    }
    func scalar(_ id: Int, type: Int, raw: Int32, flags: Int = 0) -> ChannelState {
        st(id, cmd: 5, flags: flags, extra: [type] + withUnsafeBytes(of: raw.littleEndian) { $0.map { Int($0) } })
    }

    func testOneShotSessionConnectsReadsSendsAndCloses() async throws {
        let fake = FakeTransport()
        let session = RemoteSession(wsURL: URL(string: "ws://192.168.1.100:8888/ws")!, ids: [25, 94], makeTransport: { fake })
        fake.push(#"{"data":[1,155,78,19,227],"messagecmd":0,"messagetype":48,"size":5}"#)
        fake.push(#"{"data":[25,0,0],"messagecmd":1,"messagetype":16,"size":3}"#)
        fake.push(#"{"data":[94,0,0,22,26,116,4,0],"messagecmd":5,"messagetype":16,"size":8}"#)   // 291866 mK
        try await session.connect(timeout: 3)
        let states = await session.waitForStatus([25, 94], timeout: 2)
        XCTAssertEqual(states[25]?.on, false)
        XCTAssertEqual(states[94]?.formatted(fallbackType: 22), "65.7 °F")
        try await session.send(RemoteCommands.setSwitch(25, on: true, state: states[25], family: states[25]?.family))
        await session.close()
        XCTAssertTrue(fake.closed)
        let frames = fake.sentFrames
        XCTAssertEqual(frames.first, Commands.subscribe(ids: [25, 94]))           // only what's needed
        XCTAssertEqual(Array(frames.suffix(2)), [Commands.momentary(25, pressed: true), Commands.momentary(25, pressed: false)])
        do { try await session.send([Commands.momentary(25, pressed: true)]); XCTFail("closed session sent") }
        catch { XCTAssertEqual(error as? RemoteError, .notConnected) }
    }

    func testUnreachableFailsFastWithAClearMessage() async {
        final class Refusing: WebSocketTransport, @unchecked Sendable {
            func connect(to url: URL) async throws { throw URLError(.cannotConnectToHost) }
            func send(_ text: String) async throws {}
            func receive() async throws -> String { throw URLError(.cannotConnectToHost) }
            func close() {}
        }
        let session = RemoteSession(wsURL: URL(string: "ws://192.0.2.10:8888/ws")!, ids: [94], makeTransport: { Refusing() })
        do { try await session.connect(timeout: 3); XCTFail("should fail") }
        catch let e as RemoteError {
            XCTAssertEqual(e, .unreachable("Controller refused the connection"))
            XCTAssertTrue(e.description.contains("Tailscale"))
        } catch { XCTFail("\(error)") }
    }

    func testCommands() {
        // All Interior ON (1, momentary) = press + release; OFF (2, toggle) = action 3 only
        XCTAssertEqual(RemoteCommands.tap(1, family: .momentary), [Commands.momentary(1, pressed: true), Commands.momentary(1, pressed: false)])
        XCTAssertEqual(RemoteCommands.tap(2, family: .toggle), [Commands.toggleAction(2)])
        // pump (momentary): press only when it needs to change
        let off = st(25, cmd: 1, flags: 0), on = st(25, cmd: 1, flags: 1)
        XCTAssertEqual(RemoteCommands.setSwitch(25, on: true, state: off, family: .momentary).count, 2)
        XCTAssertEqual(RemoteCommands.setSwitch(25, on: true, state: on, family: .momentary), [])
        XCTAssertEqual(RemoteCommands.setSwitch(24, on: false, state: nil, family: .toggle), [Commands.toggle(24, on: false)])
    }

    func testStatusFromCaptureValues() throws {
        let p = try fixtureProfile()
        var states: [Int: ChannelState] = [:]
        for s in [scalar(94, type: 22, raw: 291866), scalar(222, type: 14, raw: 100000), scalar(218, type: 27, raw: 53900),
                  st(25, cmd: 1, flags: 0), st(82, cmd: 1, flags: 1), st(81, cmd: 1, flags: 0), st(87, cmd: 0, flags: 1),
                  st(115, cmd: 1, flags: 128), st(117, cmd: 1, flags: 0), st(90, cmd: 0, flags: 128),
                  st(7, cmd: 1, flags: 1), st(8, cmd: 1, flags: 0), st(9, cmd: 1, flags: 0),
                  st(13, cmd: 3, flags: 1, extra: [0, 0]), st(14, cmd: 0, flags: 1),            // ceiling on, level 0
                  st(5, cmd: 3, flags: 0, extra: [0, 0]), st(6, cmd: 0, flags: 0)] { states[s.id] = s }
        let s = RVStatus.from(states: states, profile: p)
        XCTAssertEqual(s.inside(.fahrenheit)!, 65.7, accuracy: 0.05)
        XCTAssertEqual(s.stateOfCharge, 100)
        XCTAssertEqual(s.batteryVoltage!, 53.9, accuracy: 0.001)
        XCTAssertEqual(s.timberline?.mode, "Diesel")
        XCTAssertNil(s.timberline?.activity)                                       // 115 unavailable (117 Standby is ignored)
        XCTAssertEqual(s.timberline?.extras, ["Heater"])
        XCTAssertEqual(s.interiorLightsOn, 2)                                      // galley + ceiling (via button 14)
        XCTAssertEqual(s.waterPumpOn, false)
        XCTAssertEqual(s.summary(), "Inside 65.7 °F · Battery 100 % (53.9 V) · Timberline · Diesel · Lights: 2 on · Pump off")
        // Timberline off: no false "on"
        states[82] = st(82, cmd: 1, flags: 0); states[81] = st(81, cmd: 1, flags: 1)
        XCTAssertNil(RVStatus.from(states: states, profile: p).timberline)
        // the status subscribe list covers everything read
        let ids = Set(p.statusChannelIDs)
        XCTAssertTrue(ids.isSuperset(of: [94, 222, 218, 25, 81, 82, 83, 84, 115, 116, 90, 87, 95, 7, 8, 9, 13, 14, 5, 6, 26, 27]))
        XCTAssertEqual(p.masterBlinds?.up, 111); XCTAssertEqual(p.masterBlinds?.down, 112)
    }

    func testMotorMemoryIsSharedAndExpires() {
        let d = UserDefaults(suiteName: "rv-remote-tests-\(UUID().uuidString)")!
        let m = MotorMemory(defaults: d), t0 = Date(timeIntervalSince1970: 2_000_000)
        m.record(item: 34, channel: 34, at: t0)
        XCTAssertEqual(MotorMemory(defaults: d).recent(item: 34, now: t0 + 60), 34)     // a second run sees it
        XCTAssertNil(m.recent(item: 34, now: t0 + 121))                                 // older than 2 minutes
        // second "Extend awning" run within the window → stop (tap-again), no confirmation
        let a = MotorToggle.action(tapped: 34, group: [34, 35], states: [:], lastStarted: m.recent(item: 34, now: t0 + 30))
        XCTAssertEqual(a, .stop(34)); XCTAssertFalse(a.needsConfirmation(family: .toggle))
        m.record(item: 34, channel: nil)
        XCTAssertNil(m.recent(item: 34))
    }
}
