import XCTest
@testable import EmpirBusKit

final class SetpointTests: XCTestCase {
    func testQuickTapsAccumulateAndConfirmAtTarget() {
        var sp = OptimisticSetpoint()
        XCTAssertTrue(sp.tap(up: true, current: 72, unit: .fahrenheit))
        XCTAssertEqual(sp.pending, 73)
        sp.tap(up: true, current: 72, unit: .fahrenheit)           // controller hasn't answered yet
        sp.tap(up: true, current: 72, unit: .fahrenheit)
        XCTAssertEqual(sp.pending, 75)
        XCTAssertEqual(sp.statusArrived(current: 72, unit: .fahrenheit), .none)      // unchanged repeat
        XCTAssertEqual(sp.pending, 75)
        XCTAssertEqual(sp.statusArrived(current: 73, unit: .fahrenheit), .progress)  // applying taps one by one
        XCTAssertEqual(sp.pending, 75)
        XCTAssertEqual(sp.statusArrived(current: 75, unit: .fahrenheit), .confirmed)
        XCTAssertNil(sp.pending)
    }

    func testUpThenDownCancelsOut() {
        var sp = OptimisticSetpoint()
        sp.tap(up: true, current: 70, unit: .fahrenheit)
        sp.tap(up: false, current: 70, unit: .fahrenheit)
        XCTAssertEqual(sp.pending, 70)
        XCTAssertEqual(sp.statusArrived(current: 70, unit: .fahrenheit), .confirmed)
    }

    func testSingleTapConfirmedAndLearnsStep() {
        var sp = OptimisticSetpoint()                               // assumes 1 °F
        sp.tap(up: true, current: 72, unit: .fahrenheit)
        XCTAssertEqual(sp.statusArrived(current: 74, unit: .fahrenheit), .confirmed)   // controller steps 2
        XCTAssertNil(sp.pending)
        XCTAssertEqual(sp.stepF, 2)
        sp.tap(up: false, current: 74, unit: .fahrenheit)
        XCTAssertEqual(sp.pending, 72)
    }

    func testWrongWayMoveIsNotAConfirmation() {
        var sp = OptimisticSetpoint()
        sp.tap(up: true, current: 72, unit: .fahrenheit)
        XCTAssertNotEqual(sp.statusArrived(current: 71, unit: .fahrenheit), .confirmed)
        XCTAssertNotNil(sp.pending)
    }

    func testRevertOnTimeoutIsClear() {
        var sp = OptimisticSetpoint()
        sp.tap(up: true, current: 72, unit: .fahrenheit)
        XCTAssertTrue(sp.isPending)
        sp.clear()                                                  // the model does this after ~4 s of silence
        XCTAssertFalse(sp.isPending); XCTAssertNil(sp.pending)
        sp.tap(up: false, current: 72, unit: .fahrenheit)           // fresh start from the real value
        XCTAssertEqual(sp.pending, 71)
    }

    func testNoValueNoPending() {
        var sp = OptimisticSetpoint()
        XCTAssertFalse(sp.tap(up: true, current: nil, unit: .fahrenheit))
        XCTAssertNil(sp.pending)
    }

    func testCelsiusStepIsOneFahrenheit() {
        var sp = OptimisticSetpoint()
        sp.tap(up: true, current: 22.2, unit: .celsius)
        XCTAssertEqual(sp.pending!, 22.2 + 5.0 / 9.0, accuracy: 0.001)
        XCTAssertEqual(sp.statusArrived(current: 22.78, unit: .celsius), .confirmed)
    }
}
