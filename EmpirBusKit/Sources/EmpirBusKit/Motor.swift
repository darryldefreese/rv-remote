import Foundation

/// Tap-to-start / tap-to-stop motors: awning (toggle family 34/35) and the
/// motorized blinds (momentary family pairs, plus Master Blinds 111/112 = all blinds). The behaviour was confirmed on the
/// Garmin screen: tap a direction to start, tap the same direction again to stop,
/// otherwise it runs to the end of travel.
///
/// Not yet confirmed from a capture (nothing moved during the 2026-11-30 probe):
/// whether the direction channel's status reports ON (or blinks) while moving.
/// There is no separate Stop button: tapping the moving direction again stops it.
public enum MotorToggle {
    public enum Action: Equatable, Sendable {
        case start(Int)
        case stop(Int)

        public var channel: Int { switch self { case .start(let i), .stop(let i): return i } }

        /// Toggle-family frame (awning): start = action 3, stop = action 5.
        public var frame: Frame {
            switch self {
            case .start(let id): return Commands.toggle(id, on: true)
            case .stop(let id): return Commands.toggle(id, on: false)
            }
        }

        /// Frames for a channel family. Momentary (blinds): start and stop are both a
        /// press + release of the same direction; the caller waits ~150 ms between them.
        public func frames(family: ChannelFamily?) -> [Frame] {
            if family == .momentary {
                return [Commands.momentary(channel, pressed: true), Commands.momentary(channel, pressed: false)]
            }
            return [frame]
        }

        /// Only toggle-family starts (the awning 34/35) ask first. Blinds (momentary family,
        /// including Master Blinds 111/112) start immediately; stops never ask.
        public func needsConfirmation(family: ChannelFamily?) -> Bool {
            guard case .start = self else { return false }
            return family != .momentary
        }
    }

    /// A status bit that flipped this recently counts as "moving" (blinking indicator).
    public static let blinkWindow: TimeInterval = 1.2

    public static func isMoving(_ s: ChannelState?, now: Date = Date()) -> Bool {
        guard let s else { return false }
        if s.on == true { return true }
        // Blinking: two flips close together, the latest within the window. A single
        // ON -> OFF (end of travel) is not "moving".
        guard let t = s.onChangedAt, let p = s.priorOnChangedAt else { return false }
        return now.timeIntervalSince(t) < blinkWindow && t.timeIntervalSince(p) < blinkWindow
    }

    public static func runningChannel(in group: [Int], states: [Int: ChannelState], now: Date = Date()) -> Int? {
        group.first { states[$0]?.on == true } ?? group.first { isMoving(states[$0], now: now) }
    }

    /// `lastStarted`: direction this app started recently (used when status can't tell).
    public static func action(tapped: Int, group: [Int], states: [Int: ChannelState],
                              lastStarted: Int? = nil, now: Date = Date()) -> Action {
        if let running = runningChannel(in: group, states: states, now: now) { return .stop(running) }
        if let last = lastStarted, last == tapped { return .stop(last) }   // "tap again to stop"
        return .start(tapped)
    }

    // Raise All / Lower All use the controller's own Master Blinds channels (111/112),
    // which move every blind at once. Fanning out per-blind taps does NOT work: on this
    // controller each new individual blind command stops the previous blind (confirmed on the coach,
    // 2026-11-30), so the master row is just another motorToggle.

}
