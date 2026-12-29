import XCTest
@testable import EmpirBusKit

private final class MockRoverTransport: RoverTransport, @unchecked Sendable {
    var handler: @Sendable (URL) async throws -> (Data, Int)

    init(handler: @escaping @Sendable (URL) async throws -> (Data, Int)) {
        self.handler = handler
    }

    func get(url: URL) async throws -> (Data, Int) {
        try await handler(url)
    }
}

final class RoverTests: XCTestCase {
    private let sampleLatestJSON = #"""
    {"ok":true,"timestamp_et":"2026-12-19 07:23:07","timestamp_iso":"2026-12-19T07:23:07-05:00","age_seconds":51,"stale":false,"battery_v":53.1,"rover_soc_pct":100,"charge_a":0.0,"pv_v":14.0,"pv_a":0.0,"pv_w":0,"state_code":2,"state_name":"MPPT","controller_temp_c":11,"battery_temp_c":25,"today_min_v":53.1,"today_max_v":53.1,"today_max_a":0.0,"today_max_w":0,"today_ah":0,"today_wh":0,"faults_hex":"00000000","connect_s":4.28}
    """#

    private let sampleHistoryJSON = #"""
    {"ok":true,"hours":24,"count":3,"points":[{"t":"2026-12-19T07:14:01-05:00","pv_w":0,"pv_v":7.1,"battery_v":53.1,"charge_a":0.0,"state_code":0,"today_wh":0},{"t":"2026-12-19T09:15:06-05:00","pv_w":120,"pv_v":38.4,"battery_v":53.6,"charge_a":2.2,"state_code":2,"today_wh":85},{"t":"2026-12-19T12:15:06-05:00","pv_w":240,"pv_v":41.2,"battery_v":54.0,"charge_a":4.4,"state_code":2,"today_wh":420}]}
    """#

    func testDecodeLatestPayload() throws {
        let data = Data(sampleLatestJSON.utf8)
        let latest = try JSONDecoder().decode(RoverLatest.self, from: data)
        XCTAssertTrue(latest.ok)
        XCTAssertEqual(latest.timestampET, "2026-12-19 07:23:07")
        XCTAssertEqual(latest.timestampISO, "2026-12-19T07:23:07-05:00")
        XCTAssertEqual(latest.ageSeconds, 51)
        XCTAssertFalse(latest.stale)
        XCTAssertEqual(latest.batteryV, 53.1, accuracy: 0.001)
        XCTAssertEqual(latest.roverSocPct, 100)
        XCTAssertEqual(latest.pvV, 14.0, accuracy: 0.001)
        XCTAssertEqual(latest.pvW, 0)
        XCTAssertEqual(latest.stateCode, 2)
        XCTAssertEqual(latest.stateName, "MPPT")
        XCTAssertEqual(RoverSolarPresentation.wattsText(pvW: 10), "10 W")
        XCTAssertEqual(RoverSolarPresentation.detailText(pvV: 21.7, pvA: 0.5), "21.7V · 0.5A")
        XCTAssertEqual(latest.controllerTempC, 11)
        XCTAssertEqual(latest.controllerTempFahrenheit, 52)
        XCTAssertEqual(latest.faultsHex, "00000000")
        XCTAssertNotNil(latest.timestampDate)
    }

    func testDecodeHistoryPayload() throws {
        let data = Data(sampleHistoryJSON.utf8)
        let history = try JSONDecoder().decode(RoverHistoryResponse.self, from: data)
        XCTAssertTrue(history.ok)
        XCTAssertEqual(history.hours, 24)
        XCTAssertEqual(history.count, 3)
        XCTAssertEqual(history.points.count, 3)
        XCTAssertEqual(history.points[1].pvW, 120)
        XCTAssertEqual(history.points[2].batteryV, 54.0, accuracy: 0.001)
        XCTAssertEqual(history.points[2].todayWh, 420)
        XCTAssertNotNil(history.points[0].timestampDate)
    }

    func testURLNormalization() {
        XCTAssertNil(RoverAPIURL.normalize(""))
        XCTAssertNil(RoverAPIURL.normalize("   \n "))
        XCTAssertNil(RoverAPIURL.normalize("ftp://192.168.1.100:8582"))

        XCTAssertEqual(
            RoverAPIURL.normalize("192.168.1.100:8582")?.absoluteString,
            "http://192.168.1.100:8582"
        )
        XCTAssertEqual(
            RoverAPIURL.normalize("  http://192.168.1.100:8582/  ")?.absoluteString,
            "http://192.168.1.100:8582"
        )
        XCTAssertEqual(
            RoverAPIURL.normalize("http://192.168.1.100:8582/rover/latest")?.absoluteString,
            "http://192.168.1.100:8582"
        )
        XCTAssertEqual(
            RoverAPIURL.normalize("https://solar.example.ts.net:8582/rover/history?hours=12")?.absoluteString,
            "https://solar.example.ts.net:8582"
        )

        let base = RoverAPIURL.normalize("http://192.168.1.100:8582")!
        XCTAssertEqual(RoverAPIURL.latestURL(from: base).absoluteString, "http://192.168.1.100:8582/rover/latest")
        XCTAssertEqual(RoverAPIURL.historyURL(from: base, hours: 24).absoluteString, "http://192.168.1.100:8582/rover/history?hours=24")
        XCTAssertEqual(RoverAPIURL.historyURL(from: base, hours: 999).absoluteString, "http://192.168.1.100:8582/rover/history?hours=168")
        XCTAssertEqual(RoverAPIURL.historyURL(from: base, hours: 0).absoluteString, "http://192.168.1.100:8582/rover/history?hours=1")
    }

    func testStaleDetectionAndAgeDescription() throws {
        let latest = try JSONDecoder().decode(RoverLatest.self, from: Data(sampleLatestJSON.utf8))
        let ts = try XCTUnwrap(latest.timestampDate)

        XCTAssertFalse(latest.isStale(now: ts.addingTimeInterval(30)))
        XCTAssertEqual(latest.ageDescription(now: ts.addingTimeInterval(5)), "Just now")
        XCTAssertEqual(latest.ageDescription(now: ts.addingTimeInterval(42)), "42s ago")
        XCTAssertEqual(latest.ageDescription(now: ts.addingTimeInterval(185)), "3m ago")

        XCTAssertTrue(latest.isStale(now: ts.addingTimeInterval(301)))
        XCTAssertEqual(latest.ageDescription(now: ts.addingTimeInterval(7200)), "2h ago")
    }

    func testClientOfflineFromLaunchDoesNotThrow() async {
        let transport = MockRoverTransport { _ in
            throw URLError(.timedOut)
        }
        let client = RoverClient(transport: transport)
        let base = URL(string: "http://192.168.1.100:8582")!
        let state = await client.fetchSnapshot(baseURL: base)

        guard case .offline(let lastKnown, let history, let message) = state else {
            return XCTFail("Expected .offline, got \(state)")
        }
        XCTAssertNil(lastKnown)
        XCTAssertTrue(history.isEmpty)
        XCTAssertFalse(message.isEmpty)
    }

    func testClientKeepsLastKnownWhenPiGoesOffline() async {
        let latestData = Data(sampleLatestJSON.utf8)
        let historyData = Data(sampleHistoryJSON.utf8)
        let transport = MockRoverTransport { url in
            if url.path.hasSuffix("/latest") { return (latestData, 200) }
            return (historyData, 200)
        }
        let client = RoverClient(transport: transport)
        let base = URL(string: "http://192.168.1.100:8582")!

        // 1. Live fetch succeeds
        let first = await client.fetchSnapshot(baseURL: base)
        guard case .loaded(let loadedLatest, let loadedHistory, _) = first else {
            return XCTFail("Expected .loaded, got \(first)")
        }
        XCTAssertEqual(loadedLatest.stateName, "MPPT")
        XCTAssertEqual(loadedHistory.count, 3)

        // 2. Pi goes offline -> preserves last-known snapshot and sparkline history
        transport.handler = { _ in throw URLError(.cannotConnectToHost) }
        let second = await client.fetchSnapshot(baseURL: base)
        guard case .offline(let lastKnown, let keptHistory, _) = second else {
            return XCTFail("Expected .offline, got \(second)")
        }
        XCTAssertEqual(lastKnown, loadedLatest)
        XCTAssertEqual(keptHistory.count, 3)

        // 3. Reset clears cache
        await client.resetCache()
        let third = await client.fetchSnapshot(baseURL: base)
        XCTAssertNil(third.latest)
        XCTAssertTrue(third.history.isEmpty)
    }

    func testClientSucceedsWhenHistoryFails() async {
        let latestData = Data(sampleLatestJSON.utf8)
        let transport = MockRoverTransport { url in
            if url.path.hasSuffix("/latest") { return (latestData, 200) }
            throw URLError(.timedOut)
        }
        let client = RoverClient(transport: transport)
        let base = URL(string: "http://192.168.1.100:8582")!
        let state = await client.fetchSnapshot(baseURL: base)

        guard case .loaded(let latest, let history, _) = state else {
            return XCTFail("Expected .loaded even if history fails, got \(state)")
        }
        XCTAssertEqual(latest.batteryV, 53.1, accuracy: 0.001)
        XCTAssertTrue(history.isEmpty)
    }

    func testClientHandlesHTTP503AsOffline() async {
        let transport = MockRoverTransport { _ in
            (Data(#"{"ok":false,"error":"no readings yet"}"#.utf8), 503)
        }
        let client = RoverClient(transport: transport)
        let base = URL(string: "http://192.168.1.100:8582")!
        let state = await client.fetchSnapshot(baseURL: base)

        guard case .offline(let lastKnown, _, let message) = state else {
            return XCTFail("Expected .offline on HTTP 503, got \(state)")
        }
        XCTAssertNil(lastKnown)
        XCTAssertTrue(message.contains("503"))
    }

    func testSparklineNormalization() throws {
        // Empty
        let empty = RoverSparklineSeries.build(from: [], metric: .solarWatts)
        XCTAssertTrue(empty.points.isEmpty)
        XCTAssertNil(empty.latestValue)

        // Flat 0 W solar -> baseline y = 0.0
        let flatPoints = [
            RoverHistoryPoint(t: "2026-12-19T07:00:00-05:00", pvW: 0, pvV: 7.0, batteryV: 53.1, chargeA: 0, stateCode: 0, todayWh: 0),
            RoverHistoryPoint(t: "2026-12-19T07:01:00-05:00", pvW: 0, pvV: 8.0, batteryV: 53.1, chargeA: 0, stateCode: 0, todayWh: 0),
        ]
        let flatSolar = RoverSparklineSeries.build(from: flatPoints, metric: .solarWatts)
        XCTAssertEqual(flatSolar.points.map(\.y), [0.0, 0.0])

        // Flat battery voltage -> centered y = 0.5
        let flatBatt = RoverSparklineSeries.build(from: flatPoints, metric: .batteryVoltage)
        XCTAssertEqual(flatBatt.points.map(\.y), [0.5, 0.5])

        // Varying history
        let decoded = try JSONDecoder().decode(RoverHistoryResponse.self, from: Data(sampleHistoryJSON.utf8))
        let solar = RoverSparklineSeries.build(from: decoded.points, metric: .solarWatts)
        XCTAssertEqual(solar.points.count, 3)
        XCTAssertEqual(solar.points[0].x, 0.0, accuracy: 0.001)
        XCTAssertEqual(solar.points[1].x, 0.5, accuracy: 0.001)
        XCTAssertEqual(solar.points[2].x, 1.0, accuracy: 0.001)
        XCTAssertEqual(solar.points[0].y, 0.0, accuracy: 0.001)
        XCTAssertEqual(solar.points[1].y, 0.5, accuracy: 0.001)
        XCTAssertEqual(solar.points[2].y, 1.0, accuracy: 0.001)
        XCTAssertEqual(solar.maxValue, 240, accuracy: 0.001)

        let batt = RoverSparklineSeries.build(from: decoded.points, metric: .batteryVoltage)
        XCTAssertEqual(batt.minValue, 53.1, accuracy: 0.001)
        XCTAssertEqual(batt.maxValue, 54.0, accuracy: 0.001)
        XCTAssertEqual(batt.points[0].y, 0.0, accuracy: 0.001)
        XCTAssertEqual(batt.points[2].y, 1.0, accuracy: 0.001)
    }

    func testXcconfigTruncatedSchemeIsRejected() {
        XCTAssertNil(RoverAPIURL.normalize("http:"))
        XCTAssertNil(RoverAPIURL.normalize("https:"))
        XCTAssertNil(RoverAPIURL.normalize("  http:  "))
        XCTAssertNil(RoverAPIURL.normalize("http://"))
        XCTAssertNil(RoverAPIURL.normalize("http://http:"))
        XCTAssertNil(RoverAPIURL.normalize("http"))
    }

    func testPlainHostPortNormalization() {
        XCTAssertEqual(RoverAPIURL.normalize("192.168.1.100:8582")?.absoluteString, "http://192.168.1.100:8582")
        XCTAssertEqual(RoverAPIURL.normalize("solar-pi.example.ts.net:8582")?.absoluteString, "http://solar-pi.example.ts.net:8582")
        XCTAssertEqual(RoverAPIURL.normalize("http://192.168.1.100:8582")?.absoluteString, "http://192.168.1.100:8582")
        XCTAssertEqual(RoverAPIURL.normalize("https://solar-pi.example.ts.net")?.absoluteString, "https://solar-pi.example.ts.net")
        // Slashes lost but scheme kept
        XCTAssertEqual(RoverAPIURL.normalize("http:192.168.1.100:8582")?.absoluteString, "http://192.168.1.100:8582")
        XCTAssertEqual(RoverAPIURL.normalize("localhost:8582")?.absoluteString, "http://localhost:8582")
    }

    func testResolvedSettingFallsBackFromBrokenSavedValue() {
        // Broken saved "http:" (xcconfig truncation in an earlier build) -> build default
        XCTAssertEqual(RoverAPIURL.resolvedSetting(saved: "http:", buildDefault: "192.168.1.100:8582"), "192.168.1.100:8582")
        XCTAssertEqual(RoverAPIURL.resolvedSetting(saved: "", buildDefault: "192.168.1.100:8582"), "192.168.1.100:8582")
        XCTAssertEqual(RoverAPIURL.resolvedSetting(saved: nil, buildDefault: "192.168.1.100:8582"), "192.168.1.100:8582")
        // Valid saved value wins (e.g. Tailscale address typed in Settings)
        XCTAssertEqual(RoverAPIURL.resolvedSetting(saved: "solar-pi.example.ts.net:8582", buildDefault: "192.168.1.100:8582"),
                       "solar-pi.example.ts.net:8582")
        // Both broken/empty -> unconfigured
        XCTAssertEqual(RoverAPIURL.resolvedSetting(saved: "http:", buildDefault: "http:"), "")
        XCTAssertEqual(RoverAPIURL.resolvedSetting(saved: nil, buildDefault: ""), "")
    }
}

// MARK: Graceful Pi shutdown

private final class MockShutdownTransport: RoverTransport, @unchecked Sendable {
    struct Call: Sendable { let url: URL; let body: Data }
    private let lock = NSLock()
    private var _calls: [Call] = []
    var calls: [Call] { lock.lock(); defer { lock.unlock() }; return _calls }
    let status: Int
    let reply: String
    let fail: Bool

    init(status: Int = 202, reply: String = #"{"ok":true,"status":"shutting_down"}"#, fail: Bool = false) {
        self.status = status
        self.reply = reply
        self.fail = fail
    }

    func get(url: URL) async throws -> (Data, Int) { (Data(), 404) }

    func post(url: URL, jsonBody: Data) async throws -> (Data, Int) {
        lock.lock(); _calls.append(Call(url: url, body: jsonBody)); lock.unlock()
        if fail { throw URLError(.cannotConnectToHost) }
        return (Data(reply.utf8), status)
    }
}

extension RoverTests {
    func testShutdownRequestBuilding() throws {
        let base = try XCTUnwrap(RoverAPIURL.normalize("192.168.1.100:8582"))
        let req = PiShutdownRequest.build(baseURL: base)
        XCTAssertEqual(req.url.absoluteString, "http://192.168.1.100:8582/system/shutdown")
        XCTAssertEqual(req.method, "POST")
        XCTAssertEqual(req.contentType, "application/json")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: req.body) as? [String: String])
        XCTAssertEqual(json, ["confirm": "shutdown"])

        let ts = try XCTUnwrap(RoverAPIURL.normalize("solar-pi.example.ts.net:8582"))
        XCTAssertEqual(PiShutdownRequest.build(baseURL: ts).url.absoluteString,
                       "http://solar-pi.example.ts.net:8582/system/shutdown")
        let withPath = try XCTUnwrap(RoverAPIURL.normalize("http://192.168.1.100:8582/rover/latest"))
        XCTAssertEqual(PiShutdownRequest.build(baseURL: withPath).url.absoluteString,
                       "http://192.168.1.100:8582/system/shutdown")
    }

    func testShutdownReplyInterpretation() {
        XCTAssertEqual(PiShutdownRequest.interpret(status: 202, data: Data(#"{"ok":true,"status":"shutting_down"}"#.utf8)), .accepted)
        XCTAssertEqual(PiShutdownRequest.interpret(status: 202, data: Data(#"{"ok":true,"already_pending":true}"#.utf8)), .accepted)
        XCTAssertEqual(PiShutdownRequest.interpret(status: 405, data: Data()), .failed("Pi logger needs the shutdown update"))
        XCTAssertEqual(PiShutdownRequest.interpret(status: 404, data: Data()), .failed("Pi logger needs the shutdown update"))
        XCTAssertEqual(PiShutdownRequest.interpret(status: 503, data: Data()), .failed("Pi isn't set up to shut down yet"))
        XCTAssertEqual(PiShutdownRequest.interpret(status: 400, data: Data()), .failed("Pi declined shutdown (HTTP 400)"))
    }

    func testRequestShutdownPostsConfirm() async throws {
        let base = try XCTUnwrap(RoverAPIURL.normalize("192.168.1.100:8582"))
        let t = MockShutdownTransport()
        let client = RoverClient(transport: t)
        let result = await client.requestShutdown(baseURL: base)
        XCTAssertEqual(result, .accepted)
        XCTAssertEqual(t.calls.count, 1)
        XCTAssertEqual(t.calls.first?.url.path, "/system/shutdown")
        XCTAssertEqual(t.calls.first.map { String(decoding: $0.body, as: UTF8.self) }, #"{"confirm":"shutdown"}"#)
    }

    func testHomeSolarReadingHidesWhenPiHasNoData() throws {
        XCTAssertNil(RoverSolarPresentation.homeReading(from: .unconfigured))
        XCTAssertNil(RoverSolarPresentation.homeReading(from: .loading(lastKnown: nil, history: [])))
        XCTAssertNil(RoverSolarPresentation.homeReading(from: .offline(lastKnown: nil, history: [], message: "Pi logger not reachable")))
    }

    func testHomeSolarReadingUsesLatestPVAndMPPTBadge() throws {
        let latest = try JSONDecoder().decode(RoverLatest.self, from: Data(sampleLatestJSON.utf8))
        var live = latest
        live = RoverLatest(
            timestampET: latest.timestampET,
            timestampISO: latest.timestampISO,
            ageSeconds: 5,
            stale: false,
            batteryV: latest.batteryV,
            roverSocPct: latest.roverSocPct,
            chargeA: latest.chargeA,
            pvV: 21.7,
            pvA: 0.5,
            pvW: 10,
            stateCode: 2,
            stateName: "MPPT",
            controllerTempC: latest.controllerTempC,
            batteryTempC: latest.batteryTempC,
            todayMinV: latest.todayMinV,
            todayMaxV: latest.todayMaxV,
            todayMaxA: latest.todayMaxA,
            todayMaxW: latest.todayMaxW,
            todayAh: latest.todayAh,
            todayWh: latest.todayWh,
            faultsHex: latest.faultsHex,
            connectS: latest.connectS
        )
        let now = live.timestampDate ?? Date()
        let reading = try XCTUnwrap(RoverSolarPresentation.homeReading(
            from: .loaded(latest: live, history: [], fetchedAt: now),
            now: now
        ))
        XCTAssertEqual(reading.wattsText, "10 W")
        XCTAssertEqual(reading.detailText, "21.7V · 0.5A")
        XCTAssertEqual(reading.badge, RoverSolarBadge(label: "MPPT", tone: .green))

        let lastKnown = try XCTUnwrap(RoverSolarPresentation.homeReading(
            from: .offline(lastKnown: live, history: [], message: "Pi logger not reachable"),
            now: now
        ))
        XCTAssertEqual(lastKnown.badge, RoverSolarBadge(label: "Offline", tone: .orange))
        XCTAssertEqual(lastKnown.wattsText, "10 W")
    }

    func testRequestShutdownOfflineAndOldPi() async throws {
        let base = try XCTUnwrap(RoverAPIURL.normalize("192.168.1.100:8582"))
        let offline = await RoverClient(transport: MockShutdownTransport(fail: true)).requestShutdown(baseURL: base)
        XCTAssertEqual(offline, .failed("Pi logger not reachable"))
        // Older API answers POST with 405 method not allowed.
        let old = await RoverClient(transport: MockShutdownTransport(status: 405, reply: #"{"ok":false,"error":"method not allowed"}"#))
            .requestShutdown(baseURL: base)
        XCTAssertEqual(old, .failed("Pi logger needs the shutdown update"))
    }
}
