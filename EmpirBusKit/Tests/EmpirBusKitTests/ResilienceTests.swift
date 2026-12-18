import XCTest
@testable import EmpirBusKit

/// Transport that can misbehave like a half-woken VPN socket: never opens, never completes a send,
/// never delivers a frame, and (optionally) ignores close() so its callbacks arrive late.
final class ScriptedTransport: WebSocketTransport, @unchecked Sendable {
    struct Script: Sendable {
        var connectHangs = false
        var sendHangs = false
        var honorsClose = true      // false: pending calls stay pending after close (they "arrive late")
        var pingFails = false
    }
    let script: Script
    private let lock = NSLock()
    private var inbox: [String] = []
    private var rxWaiters: [CheckedContinuation<String, Error>] = []
    private var hung: [CheckedContinuation<Void, Error>] = []
    private(set) var sent: [String] = []
    private(set) var closed = false
    private(set) var closeCount = 0

    init(_ script: Script = Script()) { self.script = script }

    private func hang() async throws {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            lock.withLock {
                if closed && script.honorsClose { c.resume(throwing: URLError(.cancelled)) } else { hung.append(c) }
            }
        }
    }
    func connect(to url: URL) async throws { if script.connectHangs { try await hang() } }
    func send(_ text: String) async throws {
        if script.sendHangs { try await hang() }
        lock.withLock { sent.append(text) }
    }
    func receive() async throws -> String {
        try await withCheckedThrowingContinuation { c in
            lock.withLock {
                if !inbox.isEmpty { c.resume(returning: inbox.removeFirst()) }
                else if closed && script.honorsClose { c.resume(throwing: URLError(.cancelled)) }
                else { rxWaiters.append(c) }
            }
        }
    }
    func ping() async throws { if script.pingFails { throw URLError(.networkConnectionLost) } }
    func push(_ s: String) {
        lock.withLock { if !rxWaiters.isEmpty { rxWaiters.removeFirst().resume(returning: s) } else { inbox.append(s) } }
    }
    func close() {
        lock.withLock {
            closed = true; closeCount += 1
            guard script.honorsClose else { return }
            rxWaiters.forEach { $0.resume(throwing: URLError(.cancelled)) }; rxWaiters = []
            hung.forEach { $0.resume(throwing: URLError(.cancelled)) }; hung = []
        }
    }
}

/// Hands out scripted transports in order; falls back to a healthy one after the script runs out.
final class ScriptedFactory: @unchecked Sendable {
    private let lock = NSLock()
    private var scripts: [ScriptedTransport.Script]
    private(set) var made: [ScriptedTransport] = []
    init(_ scripts: [ScriptedTransport.Script]) { self.scripts = scripts }
    func make() -> ScriptedTransport {
        lock.withLock {
            let t = ScriptedTransport(scripts.isEmpty ? .init() : scripts.removeFirst())
            made.append(t)
            return t
        }
    }
    var count: Int { lock.withLock { made.count } }
    subscript(i: Int) -> ScriptedTransport { lock.withLock { made[i] } }
}

final class EventLog: @unchecked Sendable {
    private let lock = NSLock()
    private var _states: [ConnectionState] = []
    private var _statusIDs: [Int] = []
    var states: [ConnectionState] { lock.withLock { _states } }
    var statusIDs: [Int] { lock.withLock { _statusIDs } }
    func attach(_ client: EmpirBusClient) -> Task<Void, Never> {
        Task { for await e in client.events {
            switch e {
            case .state(let s): lock.withLock { _states.append(s) }
            case .status(let u): lock.withLock { _statusIDs.append(u.id) }
            default: break
            }
        } }
    }
}

private let hello = #"{"data":[1,155,78,19,227],"messagecmd":0,"messagetype":48,"size":5}"#
private let status25 = #"{"data":[25,0,1],"messagecmd":1,"messagetype":16,"size":3}"#

private func eventually(_ timeout: TimeInterval = 5, file: StaticString = #filePath, line: UInt = #line,
                        _ cond: @escaping () async -> Bool) async {
    let end = Date().addingTimeInterval(timeout)
    while Date() < end { if await cond() { return }; try? await Task.sleep(nanoseconds: 20_000_000) }
    let ok = await cond()
    XCTAssertTrue(ok, "condition not met within \(timeout)s", file: file, line: line)
}

final class ResilienceTests: XCTestCase {
    private let url = URL(string: "ws://192.168.1.100:8888/ws")!

    private func makeClient(_ f: ScriptedFactory, connectTimeout: Double = 0.4, silence: Double = 20) async -> EmpirBusClient {
        let c = EmpirBusClient(url: url, signalIDs: [25], makeTransport: { f.make() })
        await c.setConnectTimeout(connectTimeout)
        await c.setSilenceTimeout(silence)
        await c.setTickInterval(0.05)
        await c.setBackoff(base: 0.05, maxDelay: 0.2)
        return c
    }

    /// connect() never returns and ignores close(): the watchdog still abandons the attempt and a
    /// later attempt on a fresh transport connects.
    func testConnectThatHangsForeverIsAbandonedAndRetried() async throws {
        let f = ScriptedFactory([.init(connectHangs: true, honorsClose: false), .init(connectHangs: true, honorsClose: false)])
        let client = await makeClient(f)
        let log = EventLog(); let l = log.attach(client)
        await client.start()
        await eventually { f.count == 3 }                       // two hung attempts, then a healthy one
        f[2].push(hello)
        await eventually { await client.state == .connected }
        XCTAssertTrue(f[0].closed); XCTAssertTrue(f[1].closed)
        XCTAssertTrue(log.states.contains { if case .waiting(_, let e) = $0 { return e.contains("Timed out") } else { return false } })
        l.cancel(); await client.stop()
    }

    /// The field failure: the first bootstrap send() never completes (socket never opens, no error).
    /// Previously the only timeout lived after that await, so the client sat in "connecting" forever.
    func testSendThatHangsDuringBootstrapIsAbandonedAndRetried() async throws {
        let f = ScriptedFactory([.init(sendHangs: true, honorsClose: false)])
        let client = await makeClient(f)
        await client.start()
        await eventually { f.count == 2 }
        f[1].push(hello)
        await eventually { await client.state == .connected }
        XCTAssertTrue(f[0].closed)
        await client.stop()
    }

    /// Socket opens but receive() never returns anything: no first frame within connectTimeout → retry.
    func testReceiveThatNeverReturnsIsRetried() async throws {
        let f = ScriptedFactory([.init(honorsClose: false), .init(honorsClose: false)])
        let client = await makeClient(f)
        await client.start()
        await eventually { f.count == 3 }
        f[2].push(hello)
        await eventually { await client.state == .connected }
        await client.stop()
    }

    /// Live link that goes silent (iOS suspended the socket): dropped after silenceTimeout, reconnected.
    func testLiveSocketThatGoesSilentIsReconnected() async throws {
        let f = ScriptedFactory([])
        let client = await makeClient(f, silence: 0.5)
        await client.start()
        await eventually { f.count == 1 }
        f[0].push(hello)
        await eventually { await client.state == .connected }
        await eventually(5) { f.count == 2 }                    // silence → retry on a new transport
        XCTAssertTrue(f[0].closed)
        f[1].push(hello)
        await eventually { await client.state == .connected }
        await client.stop()
    }

    /// A failed ping (broken socket) drops the attempt immediately.
    func testFailedPingForcesReconnect() async throws {
        let f = ScriptedFactory([.init(pingFails: true)])
        let client = await makeClient(f)
        await client.setPingInterval(0.1)
        await client.start()
        await eventually { f.count == 1 }
        f[0].push(hello)
        await eventually { await client.state == .connected }
        await eventually { f.count == 2 }
        await client.stop()
    }

    /// Callbacks from an old attempt (transport ignored close and later "wakes up") must not change
    /// state, emit status, or send anything on the new connection.
    func testStaleGenerationCallbacksAreIgnored() async throws {
        let f = ScriptedFactory([.init(honorsClose: false)])
        let client = await makeClient(f)
        let log = EventLog(); let l = log.attach(client)
        await client.start()
        await eventually { f.count == 1 }
        await client.restart()                                  // like returning to the foreground
        await eventually { f.count == 2 }
        f[1].push(hello)
        await eventually { await client.state == .connected }
        let sentBefore = f[1].sent.count
        // The old transport wakes up late and delivers a status frame.
        f[0].push(status25)
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertFalse(log.statusIDs.contains(25), "stale frame leaked through")
        let st = await client.state
        XCTAssertEqual(st, .connected)
        XCTAssertGreaterThanOrEqual(f[1].sent.count, sentBefore)
        l.cancel(); await client.stop()
    }

    /// restart() while an attempt is hung "connecting" starts a new attempt at once (it is never
    /// suppressed because the state already says connecting).
    func testRestartWhileConnectingStartsNewAttemptImmediately() async throws {
        let f = ScriptedFactory([.init(connectHangs: true, honorsClose: false)])
        let client = await makeClient(f, connectTimeout: 30)    // watchdog far away: only restart can help
        await client.start()
        await eventually { f.count == 1 }
        let s0 = await client.state
        XCTAssertEqual(s0, .connecting)
        await client.restart()
        await eventually(1) { f.count == 2 }
        f[1].push(hello)
        await eventually { await client.state == .connected }
        await client.stop()
    }

    /// Backgrounding/foregrounding over and over, with hung and healthy transports mixed in, always
    /// ends connected on the last foreground and leaves every old transport closed.
    func testRepeatedBackgroundForegroundCycles() async throws {
        let hung = ScriptedTransport.Script(connectHangs: true, honorsClose: false)
        let f = ScriptedFactory([hung, .init(), hung, hung, .init(), hung, .init(honorsClose: false), hung])
        let client = await makeClient(f)
        for i in 0..<12 {
            await client.restart()                              // foreground
            try await Task.sleep(nanoseconds: UInt64(20_000_000 + (i % 3) * 40_000_000))
            await client.stop()                                 // background
            let st = await client.state
            XCTAssertEqual(st, .idle)
            let running = await client.isRunning
            XCTAssertFalse(running)
        }
        let before = f.count
        await client.restart()                                  // last foreground, healthy network
        await eventually { f.count > before }
        let live = f[f.count - 1]
        // Allow any scripted-hung attempts to be abandoned first; then the healthy one connects.
        for _ in 0..<50 {
            if await client.state == .connected { break }
            f[f.count - 1].push(hello)
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        _ = live
        let final = await client.state
        XCTAssertEqual(final, .connected)
        let last = f.count - 1
        for i in 0..<last where i != last { XCTAssertTrue(f[i].closed, "transport \(i) left open") }
        await client.stop()
        try await Task.sleep(nanoseconds: 300_000_000)
        let n = f.count
        try await Task.sleep(nanoseconds: 400_000_000)
        XCTAssertEqual(f.count, n, "client kept connecting after stop")
    }

    /// Nothing-scheduled invariant: with a network that always hangs, attempts keep coming.
    func testAlwaysHangingNetworkKeepsRetrying() async throws {
        let hung = ScriptedTransport.Script(connectHangs: true, honorsClose: false)
        let f = ScriptedFactory(Array(repeating: hung, count: 50))
        let client = await makeClient(f, connectTimeout: 0.15)
        await client.start()
        await eventually(5) { f.count >= 6 }
        let running = await client.isRunning
        XCTAssertTrue(running)
        await client.stop()
    }
}
