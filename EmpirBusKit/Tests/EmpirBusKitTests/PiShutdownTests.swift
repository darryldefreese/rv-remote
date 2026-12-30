import XCTest
@testable import EmpirBusKit

final class PiShutdownTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    func testBeginSendingFromIdleAndRetryFromFailed() {
        var monitor = PiShutdownMonitor()
        XCTAssertTrue(monitor.beginSending())
        XCTAssertEqual(monitor.state, .sending)
        XCTAssertTrue(monitor.isBusy)

        XCTAssertFalse(monitor.beginSending())
        XCTAssertEqual(monitor.state, .sending)

        monitor.requestFailed("Pi logger not reachable")
        XCTAssertEqual(monitor.state, .failed("Pi logger not reachable"))
        XCTAssertFalse(monitor.isBusy)
        XCTAssertTrue(monitor.beginSending())
        XCTAssertEqual(monitor.state, .sending)
    }

    func testCannotStartWhileShuttingDownOrPoweredOff() {
        var monitor = acceptedMonitor()
        XCTAssertFalse(monitor.beginSending())
        XCTAssertEqual(monitor.state, .shuttingDown)

        monitor.applyPoll(reachable: false, generation: monitor.pollGeneration, now: t0.addingTimeInterval(4))
        XCTAssertEqual(monitor.state, .poweredOff)
        XCTAssertFalse(monitor.beginSending())
        XCTAssertTrue(monitor.isBusy)
    }

    func testAcceptedShutdownIgnoresInFlightPollStartedBeforeAccept() {
        var monitor = PiShutdownMonitor()
        XCTAssertTrue(monitor.beginSending())
        let inFlightGeneration = monitor.pollGeneration

        monitor.requestAccepted(at: t0)
        XCTAssertEqual(monitor.state, .shuttingDown)
        XCTAssertNotEqual(monitor.pollGeneration, inFlightGeneration)

        // Immediate / in-flight success must not clear shutting down.
        monitor.applyPoll(reachable: true, generation: inFlightGeneration, now: t0.addingTimeInterval(0.2))
        XCTAssertEqual(monitor.state, .shuttingDown)

        // A stale failure from before accept must not jump to "safe to unplug".
        monitor.applyPoll(reachable: false, generation: inFlightGeneration, now: t0.addingTimeInterval(0.3))
        XCTAssertEqual(monitor.state, .shuttingDown)
    }

    func testImmediateReachablePollAfterAcceptKeepsShuttingDown() {
        var monitor = acceptedMonitor()
        let generation = monitor.pollGeneration
        monitor.applyPoll(reachable: true, generation: generation, now: t0.addingTimeInterval(1))
        XCTAssertEqual(monitor.state, .shuttingDown)
        monitor.applyPoll(reachable: true, generation: generation, now: t0.addingTimeInterval(3))
        XCTAssertEqual(monitor.state, .shuttingDown)
    }

    func testUnreachableAfterAcceptMovesToSafeToUnplug() {
        var monitor = acceptedMonitor()
        monitor.applyPoll(reachable: true, generation: monitor.pollGeneration, now: t0.addingTimeInterval(2))
        XCTAssertEqual(monitor.state, .shuttingDown)

        monitor.applyPoll(reachable: false, generation: monitor.pollGeneration, now: t0.addingTimeInterval(6))
        XCTAssertEqual(monitor.state, .poweredOff)
        XCTAssertEqual(PiShutdownPresentation.statusLabel(for: monitor.state), "Safe to unplug")
        XCTAssertEqual(PiShutdownPresentation.accessibilityLabel(for: monitor.state), "Pi is off, safe to unplug")
    }

    func testStaleSuccessAfterPoweredOffDoesNotClearOffState() {
        var monitor = acceptedMonitor()
        let shuttingDownGeneration = monitor.pollGeneration
        monitor.applyPoll(reachable: false, generation: shuttingDownGeneration, now: t0.addingTimeInterval(5))
        XCTAssertEqual(monitor.state, .poweredOff)

        // In-flight success from the shutting-down window arrives late.
        monitor.applyPoll(reachable: true, generation: shuttingDownGeneration, now: t0.addingTimeInterval(5.2))
        XCTAssertEqual(monitor.state, .poweredOff)
    }

    func testReachablePollAfterPoweredOffReturnsToIdle() {
        var monitor = acceptedMonitor()
        monitor.applyPoll(reachable: false, generation: monitor.pollGeneration, now: t0.addingTimeInterval(5))
        XCTAssertEqual(monitor.state, .poweredOff)

        monitor.applyPoll(reachable: false, generation: monitor.pollGeneration, now: t0.addingTimeInterval(20))
        XCTAssertEqual(monitor.state, .poweredOff)

        monitor.applyPoll(reachable: true, generation: monitor.pollGeneration, now: t0.addingTimeInterval(90))
        XCTAssertEqual(monitor.state, .idle)
        XCTAssertFalse(monitor.isBusy)
        XCTAssertNil(monitor.acceptedAt)
        XCTAssertNil(PiShutdownPresentation.statusLabel(for: monitor.state))
    }

    func testFullShutdownOfflineAndBackOnlineLifecycle() {
        var monitor = PiShutdownMonitor()
        XCTAssertEqual(monitor.state, .idle)

        XCTAssertTrue(monitor.beginSending())
        monitor.requestAccepted(at: t0)
        XCTAssertEqual(PiShutdownPresentation.statusLabel(for: monitor.state), "Shutting down Pi…")

        // Pi still answering for a few seconds while it halts.
        monitor.applyPoll(reachable: true, generation: monitor.pollGeneration, now: t0.addingTimeInterval(2))
        monitor.applyPoll(reachable: true, generation: monitor.pollGeneration, now: t0.addingTimeInterval(4))
        XCTAssertEqual(monitor.state, .shuttingDown)

        monitor.applyPoll(reachable: false, generation: monitor.pollGeneration, now: t0.addingTimeInterval(8))
        XCTAssertEqual(monitor.state, .poweredOff)

        // Later the RV is powered on in a new location.
        monitor.applyPoll(reachable: true, generation: monitor.pollGeneration, now: t0.addingTimeInterval(3_600))
        XCTAssertEqual(monitor.state, .idle)
    }

    func testTimeoutWhileStillReachableFails() {
        var monitor = acceptedMonitor()
        let beforeTimeout = t0.addingTimeInterval(PiShutdownMonitor.offlineTimeout - 1)
        monitor.applyPoll(reachable: true, generation: monitor.pollGeneration, now: beforeTimeout)
        monitor.applyTimeout(reachable: true, now: beforeTimeout)
        XCTAssertEqual(monitor.state, .shuttingDown)

        let timedOut = t0.addingTimeInterval(PiShutdownMonitor.offlineTimeout)
        monitor.applyTimeout(reachable: true, now: timedOut)
        XCTAssertEqual(monitor.state, .failed("Pi still online"))
        XCTAssertFalse(monitor.isBusy)
        XCTAssertEqual(PiShutdownPresentation.statusLabel(for: monitor.state), "Pi still online")
    }

    func testTimeoutWhileUnreachableMarksPoweredOff() {
        var monitor = acceptedMonitor()
        let timedOut = t0.addingTimeInterval(PiShutdownMonitor.offlineTimeout)
        monitor.applyTimeout(reachable: false, now: timedOut)
        XCTAssertEqual(monitor.state, .poweredOff)
    }

    func testTimeoutIsNoOpAfterPoweredOffOrIdle() {
        var monitor = acceptedMonitor()
        monitor.applyPoll(reachable: false, generation: monitor.pollGeneration, now: t0.addingTimeInterval(5))
        monitor.applyTimeout(reachable: true, now: t0.addingTimeInterval(PiShutdownMonitor.offlineTimeout + 5))
        XCTAssertEqual(monitor.state, .poweredOff)

        monitor.applyPoll(reachable: true, generation: monitor.pollGeneration, now: t0.addingTimeInterval(100))
        XCTAssertEqual(monitor.state, .idle)
        monitor.applyTimeout(reachable: false, now: t0.addingTimeInterval(200))
        XCTAssertEqual(monitor.state, .idle)
    }

    func testInterruptedWatchClearsWhenPiIsBackAfterTimeout() {
        var monitor = acceptedMonitor()
        monitor.noteWatchInterrupted()
        XCTAssertTrue(monitor.watchInterrupted)

        // Still inside the halt window: a reachable poll must not clear shutting down.
        monitor.applyPoll(
            reachable: true,
            generation: monitor.pollGeneration,
            now: t0.addingTimeInterval(10)
        )
        XCTAssertEqual(monitor.state, .shuttingDown)

        // After the halt window, the Pi answering again means it is back (or never left
        // while the app was away). Live solar data should restore the idle card.
        monitor.applyPoll(
            reachable: true,
            generation: monitor.pollGeneration,
            now: t0.addingTimeInterval(PiShutdownMonitor.offlineTimeout + 5)
        )
        XCTAssertEqual(monitor.state, .idle)
    }

    func testInterruptedWatchMarksPoweredOffWhenPiStaysUnreachable() {
        var monitor = acceptedMonitor()
        monitor.noteWatchInterrupted()
        monitor.applyPoll(
            reachable: false,
            generation: monitor.pollGeneration,
            now: t0.addingTimeInterval(PiShutdownMonitor.offlineTimeout + 1)
        )
        XCTAssertEqual(monitor.state, .poweredOff)
    }

    func testResetClearsShutdownAndIgnoresOldPolls() {
        var monitor = acceptedMonitor()
        let oldGeneration = monitor.pollGeneration
        monitor.reset()
        XCTAssertEqual(monitor.state, .idle)
        monitor.applyPoll(reachable: false, generation: oldGeneration, now: t0.addingTimeInterval(3))
        XCTAssertEqual(monitor.state, .idle)
    }

    func testPollIntervalSpeedsUpDuringShutdownAndWhileOff() {
        var monitor = PiShutdownMonitor()
        XCTAssertEqual(monitor.pollIntervalNanoseconds, 60_000_000_000)

        XCTAssertTrue(monitor.beginSending())
        monitor.requestAccepted(at: t0)
        XCTAssertEqual(monitor.pollIntervalNanoseconds, 2_000_000_000)

        monitor.applyPoll(reachable: false, generation: monitor.pollGeneration, now: t0.addingTimeInterval(5))
        XCTAssertEqual(monitor.pollIntervalNanoseconds, 5_000_000_000)

        monitor.applyPoll(reachable: true, generation: monitor.pollGeneration, now: t0.addingTimeInterval(50))
        XCTAssertEqual(monitor.pollIntervalNanoseconds, 60_000_000_000)
    }

    func testRoverStateReachability() throws {
        XCTAssertFalse(RoverState.unconfigured.piIsReachable)
        XCTAssertFalse(RoverState.loading(lastKnown: nil, history: []).piIsReachable)
        XCTAssertFalse(RoverState.offline(lastKnown: nil, history: [], message: "Solar monitor offline").piIsReachable)

        let latest = try JSONDecoder().decode(RoverLatest.self, from: Data(sampleLatestJSON.utf8))
        XCTAssertTrue(RoverState.loaded(latest: latest, history: [], fetchedAt: t0).piIsReachable)
    }

    func testMonitorFollowsRoverClientSnapshotsAcrossShutdown() async throws {
        let latestData = Data(sampleLatestJSON.utf8)
        let historyData = Data(#"{"ok":true,"hours":24,"count":0,"points":[]}"#.utf8)
        let transport = ShutdownLifecycleTransport(latest: latestData, history: historyData)
        let client = RoverClient(transport: transport)
        let base = try XCTUnwrap(RoverAPIURL.normalize("192.168.1.100:8582"))
        var monitor = PiShutdownMonitor()

        // Live solar before shutdown.
        var snapshot = await client.fetchSnapshot(baseURL: base, now: t0)
        XCTAssertTrue(snapshot.piIsReachable)
        monitor.applyPoll(reachable: snapshot.piIsReachable, generation: monitor.pollGeneration, now: t0)
        XCTAssertEqual(monitor.state, .idle)

        XCTAssertTrue(monitor.beginSending())
        let inFlightGeneration = monitor.pollGeneration
        let shutdown = await client.requestShutdown(baseURL: base)
        XCTAssertEqual(shutdown, .accepted)
        monitor.requestAccepted(at: t0)

        // In-flight snapshot that started before accept still sees a live Pi.
        snapshot = await client.fetchSnapshot(baseURL: base, now: t0.addingTimeInterval(0.4))
        XCTAssertTrue(snapshot.piIsReachable)
        monitor.applyPoll(reachable: snapshot.piIsReachable, generation: inFlightGeneration, now: t0.addingTimeInterval(0.4))
        XCTAssertEqual(monitor.state, .shuttingDown)

        // Fresh poll while the Pi is still halting.
        snapshot = await client.fetchSnapshot(baseURL: base, now: t0.addingTimeInterval(2))
        monitor.applyPoll(reachable: snapshot.piIsReachable, generation: monitor.pollGeneration, now: t0.addingTimeInterval(2))
        XCTAssertEqual(monitor.state, .shuttingDown)

        // Pi drops off the network.
        transport.reachable = false
        snapshot = await client.fetchSnapshot(baseURL: base, now: t0.addingTimeInterval(7))
        XCTAssertFalse(snapshot.piIsReachable)
        monitor.applyPoll(reachable: snapshot.piIsReachable, generation: monitor.pollGeneration, now: t0.addingTimeInterval(7))
        XCTAssertEqual(monitor.state, .poweredOff)

        // Pi boots again later.
        transport.reachable = true
        snapshot = await client.fetchSnapshot(baseURL: base, now: t0.addingTimeInterval(120))
        XCTAssertTrue(snapshot.piIsReachable)
        monitor.applyPoll(reachable: snapshot.piIsReachable, generation: monitor.pollGeneration, now: t0.addingTimeInterval(120))
        XCTAssertEqual(monitor.state, .idle)
    }

    private func acceptedMonitor() -> PiShutdownMonitor {
        var monitor = PiShutdownMonitor()
        XCTAssertTrue(monitor.beginSending())
        monitor.requestAccepted(at: t0)
        return monitor
    }

    private let sampleLatestJSON = #"""
    {"ok":true,"timestamp_et":"2026-12-19 07:23:07","timestamp_iso":"2026-12-19T07:23:07-05:00","age_seconds":51,"stale":false,"battery_v":53.1,"rover_soc_pct":100,"charge_a":0.0,"pv_v":14.0,"pv_a":0.0,"pv_w":0,"state_code":2,"state_name":"MPPT","controller_temp_c":11,"battery_temp_c":25,"today_min_v":53.1,"today_max_v":53.1,"today_max_a":0.0,"today_max_w":0,"today_ah":0,"today_wh":0,"faults_hex":"00000000","connect_s":4.28}
    """#
}

/// Pi that accepts shutdown, then can be flipped offline and back on.
private final class ShutdownLifecycleTransport: RoverTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var _reachable = true
    var reachable: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _reachable }
        set { lock.lock(); _reachable = newValue; lock.unlock() }
    }

    let latest: Data
    let history: Data

    init(latest: Data, history: Data) {
        self.latest = latest
        self.history = history
    }

    func get(url: URL) async throws -> (Data, Int) {
        guard reachable else { throw URLError(.cannotConnectToHost) }
        if url.path.hasSuffix("/latest") { return (latest, 200) }
        return (history, 200)
    }

    func post(url: URL, jsonBody: Data) async throws -> (Data, Int) {
        guard reachable else { throw URLError(.cannotConnectToHost) }
        return (Data(#"{"ok":true,"status":"shutting_down"}"#.utf8), 202)
    }
}
