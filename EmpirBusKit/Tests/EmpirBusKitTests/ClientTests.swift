import XCTest
@testable import EmpirBusKit

/// In-memory WebSocket: test pushes inbound frames, inspects outbound ones.
final class FakeTransport: WebSocketTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var inbox: [String] = []
    private var waiters: [CheckedContinuation<String, Error>] = []
    private(set) var sent: [String] = []
    var closed = false

    func connect(to url: URL) async throws {}
    func send(_ text: String) async throws { lock.withLock { sent.append(text) } }
    func receive() async throws -> String {
        try await withCheckedThrowingContinuation { c in
            lock.withLock {
                if !inbox.isEmpty { c.resume(returning: inbox.removeFirst()) } else { waiters.append(c) }
            }
        }
    }
    func push(_ s: String) {
        lock.withLock {
            if !waiters.isEmpty { waiters.removeFirst().resume(returning: s) } else { inbox.append(s) }
        }
    }
    func close() {
        lock.withLock { closed = true; waiters.forEach { $0.resume(throwing: URLError(.cancelled)) }; waiters = [] }
    }
    var sentFrames: [Frame] { lock.withLock { sent.compactMap { try? FrameCodec.decode($0) } } }
}

final class ClientTests: XCTestCase {
    func testClientBootstrapsDecodesAndSends() async throws {
        let fake = FakeTransport()
        let client = EmpirBusClient(url: URL(string: "ws://192.168.1.100:8888/ws")!, signalIDs: [25, 5],
                                    makeTransport: { fake })
        await client.start()
        fake.push(#"{"data":[1,155,78,19,227],"messagecmd":0,"messagetype":48,"size":5}"#)
        fake.push(#"{"data":[25,0,1],"messagecmd":1,"messagetype":16,"size":3}"#)

        var gotStatus: StatusUpdate?
        var connected = false
        for await e in client.events {
            switch e {
            case .state(.connected): connected = true
            case .status(let u): gotStatus = u
            default: break
            }
            if gotStatus != nil && connected { break }
        }
        XCTAssertEqual(gotStatus?.id, 25); XCTAssertEqual(gotStatus?.flags.on, true)
        let ok = await client.send(Commands.momentary(25, pressed: true))
        XCTAssertTrue(ok)
        let frames = fake.sentFrames
        XCTAssertEqual(frames[0], Commands.subscribe(ids: [5, 25]))
        XCTAssertEqual(frames[1], Commands.subscribeN2K())
        XCTAssertEqual(Array(frames[2...3]), [Commands.systemRequest(), Commands.systemRequest()])
        XCTAssertEqual(frames.last, Commands.momentary(25, pressed: true))
        await client.stop()
        XCTAssertTrue(fake.closed)
        let state = await client.state
        XCTAssertEqual(state, .idle)
    }
}

/// Hands out a new FakeTransport per connection attempt (as the real client's factory does).
final class TransportFactory: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var made: [FakeTransport] = []
    func make() -> FakeTransport {
        let t = FakeTransport()
        lock.withLock { made.append(t) }
        return t
    }
    var count: Int { lock.withLock { made.count } }
    subscript(i: Int) -> FakeTransport { lock.withLock { made[i] } }
}

private let hello = #"{"data":[1,155,78,19,227],"messagecmd":0,"messagetype":48,"size":5}"#

private func waitUntil(_ timeout: TimeInterval = 3, _ cond: @escaping () async -> Bool) async -> Bool {
    let end = Date().addingTimeInterval(timeout)
    while Date() < end {
        if await cond() { return true }
        try? await Task.sleep(nanoseconds: 20_000_000)
    }
    return await cond()
}

private func expectEventually(_ timeout: TimeInterval = 3, file: StaticString = #filePath, line: UInt = #line,
                              _ cond: @escaping () async -> Bool) async {
    let ok = await waitUntil(timeout, cond)
    XCTAssertTrue(ok, "condition not met within \(timeout)s", file: file, line: line)
}

final class ClientRaceTests: XCTestCase {
    private let url = URL(string: "ws://192.168.1.100:8888/ws")!

    /// Background→foreground: stop() then start() back to back must end connected, with the old
    /// socket closed and a *fresh* transport carrying the new connection.
    func testStopThenStartEndsConnectedOnFreshTransport() async throws {
        let f = TransportFactory()
        let client = EmpirBusClient(url: url, signalIDs: [25], makeTransport: { f.make() })
        await client.start()
        await expectEventually { f.count == 1 }
        f[0].push(hello)
        await expectEventually { await client.state == .connected }

        await client.stop()
        await client.start()                       // resume lands immediately after the stop
        await expectEventually { f.count == 2 }
        XCTAssertTrue(f[0].closed)
        f[1].push(hello)
        await expectEventually { await client.state == .connected }
        XCTAssertFalse(f[1].closed)
        let ok = await client.send(Commands.momentary(25, pressed: true))
        XCTAssertTrue(ok)
        XCTAssertTrue(f[1].sentFrames.contains(Commands.momentary(25, pressed: true)))
        await client.stop()
    }

    /// The race from the field: a stop that was queued *before* a resume but runs after the new
    /// start must not leave the client stopped. Models it as start(); [stale stop]; restart().
    func testStaleLoopCannotDisturbNewerConnection() async throws {
        let f = TransportFactory()
        let client = EmpirBusClient(url: url, signalIDs: [25], makeTransport: { f.make() })
        var states: [ConnectionState] = []
        let listener = Task { for await e in client.events { if case .state(let s) = e { states.append(s) } } }
        await client.start()
        await expectEventually { f.count == 1 }
        // Rapid churn: none of these may leave the actor wedged or the final loop dead.
        for _ in 0..<5 { await client.restart() }
        await expectEventually { f.count == 6 }
        let last = f[5]
        last.push(hello)
        await expectEventually { await client.state == .connected }
        // Give the five cancelled loops time to unwind; the live one must stay connected.
        try await Task.sleep(nanoseconds: 300_000_000)
        let st = await client.state
        XCTAssertEqual(st, .connected)
        let running = await client.isRunning
        XCTAssertTrue(running)
        for i in 0..<5 { XCTAssertTrue(f[i].closed) }
        XCTAssertFalse(last.closed)
        listener.cancel()
        await client.stop()
    }

    func testStopLeavesIdleAndStaysStopped() async throws {
        let f = TransportFactory()
        let client = EmpirBusClient(url: url, signalIDs: [25], makeTransport: { f.make() })
        await client.start()
        await expectEventually { f.count == 1 }
        f[0].push(hello)
        await expectEventually { await client.state == .connected }
        await client.stop()
        try await Task.sleep(nanoseconds: 300_000_000)
        let st = await client.state
        XCTAssertEqual(st, .idle)
        XCTAssertEqual(f.count, 1)                 // no zombie reconnect after stop
    }

    /// A dead network (no frame ever arrives) is abandoned after connectTimeout and retried on a
    /// new transport, instead of hanging for URLSession's 30–60 s.
    func testConnectTimeoutRetriesQuickly() async throws {
        let f = TransportFactory()
        let client = EmpirBusClient(url: url, signalIDs: [25], makeTransport: { f.make() })
        await client.setConnectTimeout(0.5)
        await client.start()
        await expectEventually(5) { f.count >= 2 }      // 1 s tick + 0.5 s backoff
        XCTAssertTrue(f[0].closed)
        await client.stop()
    }

    func testBackoffIsShortAndResetsOnRestart() async throws {
        var b = Backoff(base: 0.5, maxDelay: 8)
        XCTAssertEqual((0..<6).map { _ in b.next() }, [0.5, 1, 2, 4, 8, 8])
        b.reset()
        XCTAssertEqual(b.next(), 0.5)
    }
}
