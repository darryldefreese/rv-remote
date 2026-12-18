import Foundation

/// Optimistic thermostat setpoint. Each +/- tap moves a pending value at once (the UI shows it
/// dimmed); the real value arrives later as a status update of channel 71.
///
/// - Quick taps accumulate: 72 → 73 → 74.
/// - A status update that reaches the pending value, or a single outstanding tap that moved the
///   right way, confirms it (and teaches the real step size, in °F).
/// - Partial progress (the controller applying taps one by one) keeps the pending value and
///   asks the caller to extend the timeout.
/// - No confirmation within the window: the caller calls `clear()` and the real value shows again.
public struct OptimisticSetpoint: Equatable, Sendable {
    public enum Outcome: Equatable, Sendable { case none, confirmed, progress }

    public private(set) var pending: Double?
    /// °F per tap; 1 until a confirmed single tap shows otherwise.
    public var stepF: Double
    private var lastConfirmed: Double?
    private var taps = 0
    private var direction = 0

    public init(stepF: Double = 1) { self.stepF = (0.5...5).contains(stepF) ? stepF : 1 }

    public var isPending: Bool { pending != nil }

    private func step(_ unit: TemperatureUnit) -> Double { unit == .fahrenheit ? stepF : stepF * 5 / 9 }

    /// Register a tap. `current` is the controller's confirmed value in the user's unit.
    /// Returns false (nothing pending) when no value is known yet.
    @discardableResult
    public mutating func tap(up: Bool, current: Double?, unit: TemperatureUnit) -> Bool {
        guard let base = pending ?? current else { return false }
        if pending == nil { lastConfirmed = current; taps = 0 }
        pending = base + (up ? step(unit) : -step(unit))
        taps += 1
        direction = up ? 1 : -1
        return true
    }

    /// Feed every status update of the setpoint channel (confirmed value in the user's unit).
    public mutating func statusArrived(current cur: Double, unit: TemperatureUnit) -> Outcome {
        guard let target = pending else { return .none }
        let half = step(unit) / 2
        if let last = lastConfirmed, abs(cur - last) > 0.01 {
            let moved = cur - last
            if taps == 1, moved * Double(direction) > 0 {
                let f = unit == .fahrenheit ? abs(moved) : abs(moved) * 9 / 5
                if (0.5...5).contains(f) { stepF = f }
                clear(); return .confirmed
            }
            lastConfirmed = cur
            if abs(cur - target) < half { clear(); return .confirmed }
            return .progress
        }
        if abs(cur - target) < half { clear(); return .confirmed }
        return .none
    }

    public mutating func clear() { pending = nil; taps = 0; lastConfirmed = nil; direction = 0 }
}
