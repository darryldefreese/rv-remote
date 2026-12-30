import Foundation

/// UI state for the "Shut down Pi" control on the Solar card.
public enum PiShutdownState: Equatable, Sendable {
    case idle
    case sending
    case shuttingDown
    /// Pi stopped answering after a shutdown request; safe to remove power.
    case poweredOff
    case failed(String)
}

/// Pure state machine for graceful Pi shutdown feedback.
///
/// Polls started before a transition carry an older `pollGeneration` and are ignored, so an
/// in-flight solar fetch cannot clear "Shutting down Pi…" or revive a stale status.
public struct PiShutdownMonitor: Equatable, Sendable {
    /// How long to wait for the Pi to stop answering after shutdown is accepted.
    public static let offlineTimeout: TimeInterval = 40
    /// Fast poll while waiting for the Pi to halt.
    public static let shutdownPollInterval: TimeInterval = 2
    /// Poll while the Pi is off, so the card clears soon after it boots again.
    public static let returnPollInterval: TimeInterval = 5

    public private(set) var state: PiShutdownState = .idle
    /// Capture this when a poll starts; `applyPoll` ignores a mismatched generation.
    public private(set) var pollGeneration: Int = 0
    public private(set) var acceptedAt: Date?
    /// True after polling was paused (for example the app went to the background) mid-shutdown.
    public private(set) var watchInterrupted = false

    public init() {}

    public var isBusy: Bool {
        switch state {
        case .sending, .shuttingDown, .poweredOff:
            return true
        case .idle, .failed:
            return false
        }
    }

    /// Starts a shutdown attempt. Returns false when one is already in flight or the Pi is off.
    @discardableResult
    public mutating func beginSending() -> Bool {
        switch state {
        case .sending, .shuttingDown, .poweredOff:
            return false
        case .idle, .failed:
            state = .sending
            return true
        }
    }

    public mutating func requestFailed(_ message: String) {
        guard case .sending = state else { return }
        state = .failed(message)
    }

    public mutating func requestAccepted(at date: Date = Date()) {
        guard case .sending = state else { return }
        state = .shuttingDown
        acceptedAt = date
        watchInterrupted = false
        pollGeneration += 1
    }

    /// Marks that shutdown watching paused, so a later reachable poll after the timeout
    /// can clear a cycle that finished while the app was away.
    public mutating func noteWatchInterrupted() {
        switch state {
        case .shuttingDown, .poweredOff:
            watchInterrupted = true
        default:
            break
        }
    }

    /// Applies a solar/Pi poll. `generation` must be the value captured when the poll started.
    public mutating func applyPoll(reachable: Bool, generation: Int, now: Date = Date()) {
        guard generation == pollGeneration else { return }
        switch state {
        case .shuttingDown:
            if !reachable {
                enterPoweredOff()
            } else if watchInterrupted, hasTimedOut(now: now) {
                // App was away across the halt window and the Pi is answering again.
                enterIdle()
            }
        case .poweredOff:
            if reachable {
                enterIdle()
            }
        case .idle, .sending, .failed:
            break
        }
    }

    /// Ends the wait-for-offline window. Unreachable → off; still reachable → shutdown did not finish.
    public mutating func applyTimeout(reachable: Bool, now: Date = Date()) {
        guard case .shuttingDown = state else { return }
        guard hasTimedOut(now: now) else { return }
        if reachable {
            if watchInterrupted {
                enterIdle()
            } else {
                state = .failed("Pi still online")
                acceptedAt = nil
                watchInterrupted = false
                pollGeneration += 1
            }
        } else {
            enterPoweredOff()
        }
    }

    public mutating func reset() {
        state = .idle
        acceptedAt = nil
        watchInterrupted = false
        pollGeneration += 1
    }

    public func hasTimedOut(now: Date = Date()) -> Bool {
        guard case .shuttingDown = state, let acceptedAt else { return false }
        return now.timeIntervalSince(acceptedAt) >= Self.offlineTimeout
    }

    public var pollIntervalNanoseconds: UInt64 {
        switch state {
        case .shuttingDown:
            return UInt64(Self.shutdownPollInterval * 1_000_000_000)
        case .poweredOff:
            return UInt64(Self.returnPollInterval * 1_000_000_000)
        default:
            return 60_000_000_000
        }
    }

    private mutating func enterPoweredOff() {
        state = .poweredOff
        watchInterrupted = false
        pollGeneration += 1
    }

    private mutating func enterIdle() {
        state = .idle
        acceptedAt = nil
        watchInterrupted = false
        pollGeneration += 1
    }
}

public enum PiShutdownPresentation {
    /// Short status shown on the Solar card row. Nil means no extra shutdown label.
    public static func statusLabel(for state: PiShutdownState) -> String? {
        switch state {
        case .shuttingDown:
            return "Shutting down Pi…"
        case .poweredOff:
            return "Safe to unplug"
        case .failed(let message):
            return message
        case .idle, .sending:
            return nil
        }
    }

    public static func accessibilityLabel(for state: PiShutdownState) -> String? {
        switch state {
        case .poweredOff:
            return "Pi is off, safe to unplug"
        default:
            return statusLabel(for: state)
        }
    }
}

extension RoverState {
    /// True when the Pi answered with a live solar snapshot.
    public var piIsReachable: Bool {
        if case .loaded = self { return true }
        return false
    }
}
