import Foundation

/// Pure (I/O-free) session logic: decides what to send in response to
/// connection open, received frames and timer ticks. Unit-tested.
public struct SessionLogic: Sendable {
    public struct Options: Sendable {
        /// Send the 128/0 ack on a timer as well as in reply to WDU heartbeats.
        /// The browser was observed doing this every ~4 s; the Garmin client source
        /// acks received type-48/cmd-5 heartbeats. We do both by default.
        public var periodicHeartbeat: Bool = true
        public var heartbeatInterval: TimeInterval = 4
        /// If no status frame arrives this long after subscribing, send the empty
        /// "subscribe all" frame used by garmin-empirbus-ts as a fallback.
        public var fallbackSubscribeAfter: TimeInterval = 6
        public init() {}
    }

    public var options: Options
    public private(set) var subscribedIDs: [Int] = []
    private var openedAt: Date?
    private var lastHeartbeatSent: Date?
    private var sawAnyFrame = false
    private var sawStatus = false
    private var fallbackSent = false

    public init(options: Options = Options()) { self.options = options }

    /// Frames to send right after the WebSocket opens.
    public mutating func onOpen(ids: [Int], now: Date = Date()) -> [Frame] {
        openedAt = now
        lastHeartbeatSent = now
        sawAnyFrame = false; sawStatus = false; fallbackSent = false
        subscribedIDs = Array(Set(ids)).sorted()
        var out: [Frame] = []
        out.append(subscribedIDs.isEmpty ? Commands.subscribeAllEmpty() : Commands.subscribe(ids: subscribedIDs))
        out.append(Commands.subscribeN2K())
        return out
    }

    public mutating func onReceive(_ f: Frame, now: Date = Date()) -> [Frame] {
        var out: [Frame] = []
        if !sawAnyFrame {
            sawAnyFrame = true
            // Garmin client sends this twice after the first received frame.
            out += [Commands.systemRequest(), Commands.systemRequest()]
        }
        if f.messageType == MessageType.systemCmd && f.messageCmd == 5 {
            out.append(Commands.heartbeatAck())
            lastHeartbeatSent = now
        }
        if f.messageType == MessageType.mfdStatus { sawStatus = true }
        return out
    }

    public mutating func onTick(now: Date = Date()) -> [Frame] {
        guard let openedAt else { return [] }
        var out: [Frame] = []
        if options.periodicHeartbeat,
           now.timeIntervalSince(lastHeartbeatSent ?? openedAt) >= options.heartbeatInterval {
            out.append(Commands.heartbeatAck())
            lastHeartbeatSent = now
        }
        if !sawStatus, !fallbackSent, !subscribedIDs.isEmpty,
           now.timeIntervalSince(openedAt) >= options.fallbackSubscribeAfter {
            fallbackSent = true
            out.append(Commands.subscribeAllEmpty())
        }
        return out
    }

    public mutating func onClose() { openedAt = nil }
}

/// Exponential reconnect backoff: 1, 2, 4, 8, 16, 30, 30... seconds.
public struct Backoff: Sendable {
    public var base: TimeInterval = 1
    public var maxDelay: TimeInterval = 30
    public private(set) var attempt = 0
    public init(base: TimeInterval = 1, maxDelay: TimeInterval = 30) { self.base = base; self.maxDelay = maxDelay }
    public mutating func next() -> TimeInterval {
        let d = min(maxDelay, base * pow(2, Double(attempt)))
        attempt += 1
        return d
    }
    public mutating func reset() { attempt = 0 }
}
