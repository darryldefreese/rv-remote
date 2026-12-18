import XCTest
@testable import EmpirBusKit

final class SessionTests: XCTestCase {
    func testBootstrapHeartbeatAndFallback() {
        var s = SessionLogic()
        let t0 = Date(timeIntervalSince1970: 1000)
        let open = s.onOpen(ids: [7, 5, 5, 300], now: t0)
        XCTAssertEqual(open.count, 2)
        XCTAssertEqual(open[0].data, [3, 0, 5, 0, 7, 0, 44, 1])   // deduped + sorted
        XCTAssertEqual(open[1], Commands.subscribeN2K())
        // first rx frame -> 2x system request
        XCTAssertEqual(s.onReceive(Frame(48, 0, [1, 155, 78, 19, 227]), now: t0), [Commands.systemRequest(), Commands.systemRequest()])
        // WDU heartbeat -> ack
        XCTAssertEqual(s.onReceive(Frame(48, 5, []), now: t0.addingTimeInterval(1)), [Commands.heartbeatAck()])
        XCTAssertEqual(s.onTick(now: t0.addingTimeInterval(3)), [])
        XCTAssertEqual(s.onTick(now: t0.addingTimeInterval(5.1)), [Commands.heartbeatAck()])
        // no status after 6 s -> one empty subscribe fallback
        XCTAssertEqual(s.onTick(now: t0.addingTimeInterval(6.5)), [Commands.subscribeAllEmpty()])
        XCTAssertEqual(s.onTick(now: t0.addingTimeInterval(7)), [])
    }

    func testNoFallbackWhenStatusArrives() {
        var s = SessionLogic()
        let t0 = Date(timeIntervalSince1970: 0)
        _ = s.onOpen(ids: [1], now: t0)
        _ = s.onReceive(Frame(16, 0, [1, 0, 1]), now: t0)
        XCTAssertEqual(s.onTick(now: t0.addingTimeInterval(4)), [Commands.heartbeatAck()])
        XCTAssertFalse(s.onTick(now: t0.addingTimeInterval(9)).contains(Commands.subscribeAllEmpty()))
    }

    func testEmptyIDsSubscribesAll() {
        var s = SessionLogic()
        XCTAssertEqual(s.onOpen(ids: []).first, Commands.subscribeAllEmpty())
    }

    func testBackoff() {
        var b = Backoff()
        XCTAssertEqual((0..<7).map { _ in b.next() }, [1, 2, 4, 8, 16, 30, 30])
        b.reset(); XCTAssertEqual(b.next(), 1)
    }
}

final class ErrorTextTests: XCTestCase {
    func testShortDescriptions() {
        XCTAssertEqual(EmpirBusClient.shortDescription(URLError(.timedOut)), "Timed out (no data from controller)")
        XCTAssertEqual(EmpirBusClient.shortDescription(NSError(domain: NSURLErrorDomain, code: NSURLErrorCannotConnectToHost)),
                       "Controller refused the connection")
    }
}
