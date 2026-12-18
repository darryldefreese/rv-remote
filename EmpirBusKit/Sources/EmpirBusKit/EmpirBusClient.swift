import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Abstract text WebSocket so the client can be tested with a fake.
public protocol WebSocketTransport: AnyObject, Sendable {
    func connect(to url: URL) async throws
    func send(_ text: String) async throws
    func receive() async throws -> String
    /// Round-trip liveness probe (WebSocket ping/pong). Default: no-op for transports without one.
    func ping() async throws
    /// Must cause every pending `connect`/`send`/`receive`/`ping` to finish promptly (with an error).
    func close()
}

extension WebSocketTransport {
    public func ping() async throws {}
}

/// One URLSession + one WebSocket task, used for exactly one connection attempt and then thrown away.
public final class URLSessionWebSocketTransport: NSObject, WebSocketTransport, @unchecked Sendable {
    private var task: URLSessionWebSocketTask?
    private let session: URLSession
    private let lock = NSLock()

    public init(configuration: URLSessionConfiguration = .default) {
        // Bounds the HTTP upgrade and idle gaps. It is NOT trusted to fire: URLSession can leave a
        // websocket task connecting forever on a half-woken VPN path, so the client runs its own
        // watchdog (`EmpirBusClient.connectTimeout`) that closes this transport and retries.
        configuration.timeoutIntervalForRequest = 8
        configuration.urlCache = nil
        self.session = URLSession(configuration: configuration)
    }

    public func connect(to url: URL) async throws {
        var req = URLRequest(url: url)
        req.timeoutInterval = 8
        let t = session.webSocketTask(with: req)
        t.maximumMessageSize = 4 * 1024 * 1024
        lock.withLock { task = t }
        t.resume()
    }

    private var current: URLSessionWebSocketTask? { lock.withLock { task } }

    public func send(_ text: String) async throws {
        guard let t = current else { throw URLError(.notConnectedToInternet) }
        try await t.send(.string(text))
    }

    public func receive() async throws -> String {
        guard let t = current else { throw URLError(.notConnectedToInternet) }
        switch try await t.receive() {
        case .string(let s): return s
        case .data(let d): return String(decoding: d, as: UTF8.self)
        @unknown default: return ""
        }
    }

    public func ping() async throws {
        guard let t = current else { throw URLError(.notConnectedToInternet) }
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            t.sendPing { error in
                if let error { c.resume(throwing: error) } else { c.resume() }
            }
        }
    }

    /// Hard stop. `invalidateAndCancel()` (not a graceful close handshake, which can itself hang on a
    /// dead socket) fails every outstanding send/receive/ping straight away.
    public func close() {
        let t: URLSessionWebSocketTask? = lock.withLock { let t = task; task = nil; return t }
        t?.cancel(with: .goingAway, reason: nil)
        session.invalidateAndCancel()
    }
}

public enum ConnectionState: Equatable, Sendable {
    case idle
    case connecting
    case connected
    case waiting(retryIn: TimeInterval, lastError: String)
}

public enum ClientEvent: Sendable {
    case state(ConnectionState)
    case status(StatusUpdate)
    case frame(outgoing: Bool, text: String)
    case traffic(bytesIn: Int, bytesOut: Int)
}

/// Owns the WebSocket: bootstrap, heartbeats, status decoding, reconnect with
/// backoff. Consume `events` from the UI. Call `stop()` when the app backgrounds.
///
/// Design rule: **retries are driven by timers, never by awaiting the network.**
/// Each connection attempt gets a body task (connect → subscribe → read loop) and a monitor
/// task (watchdog + heartbeats + pings). Whatever the transport does — hang in `connect`, hang in
/// `send`, never return from `receive` — the monitor fails the attempt after `connectTimeout`
/// (not live yet) or `silenceTimeout` (live but silent), closes the transport, and schedules the
/// next attempt on a plain sleep timer. While the client is running there is always either an
/// attempt in flight (with a monitor) or a retry timer pending; there is no state with nothing
/// scheduled.
///
/// Two counters make late callbacks harmless: `generation` changes on start/restart/stop, and
/// `attempt` changes on every attempt. Anything from an older generation/attempt is ignored.
public actor EmpirBusClient {
    public nonisolated let events: AsyncStream<ClientEvent>
    private let continuation: AsyncStream<ClientEvent>.Continuation
    private let makeTransport: @Sendable () -> WebSocketTransport
    private var transport: WebSocketTransport?
    private var logic: SessionLogic
    private var backoff = Backoff(base: 0.5, maxDelay: 8)
    private var url: URL
    private var ids: [Int]
    private var bytesIn = 0
    private var bytesOut = 0
    public private(set) var state: ConnectionState = .idle

    // supervisor state
    private var generation = 0
    private var attempt = 0
    private var running = false
    private var live = false
    private var attemptStartedAt = Date()
    private var lastAlive = Date()          // last frame or pong
    private var lastFrameAt: Date?
    private var lastPingAt = Date.distantPast
    private var bodyTask: Task<Void, Never>?
    private var monitorTask: Task<Void, Never>?
    private var retryTask: Task<Void, Never>?

    /// Treat a live link as dead if nothing at all is received for this long.
    public var silenceTimeout: TimeInterval = 20
    /// Abandon an attempt that is not live (no first frame) after this long, then retry.
    public var connectTimeout: TimeInterval = 5
    /// Watchdog / heartbeat tick.
    public var tickInterval: TimeInterval = 0.5
    /// Ping a live socket this often (a failed ping drops the attempt at once).
    public var pingInterval: TimeInterval = 5

    public init(url: URL, signalIDs: [Int], options: SessionLogic.Options = .init(),
                makeTransport: @escaping @Sendable () -> WebSocketTransport = { URLSessionWebSocketTransport() }) {
        self.url = url
        self.ids = signalIDs
        self.logic = SessionLogic(options: options)
        self.makeTransport = makeTransport
        var c: AsyncStream<ClientEvent>.Continuation!
        self.events = AsyncStream(bufferingPolicy: .bufferingNewest(2000)) { c = $0 }
        self.continuation = c
    }

    public func setConnectTimeout(_ t: TimeInterval) { connectTimeout = t }
    public func setSilenceTimeout(_ t: TimeInterval) { silenceTimeout = t }
    public func setTickInterval(_ t: TimeInterval) { tickInterval = t }
    public func setPingInterval(_ t: TimeInterval) { pingInterval = t }
    public func setBackoff(base: TimeInterval, maxDelay: TimeInterval) { backoff = Backoff(base: base, maxDelay: maxDelay) }

    public func update(url: URL, signalIDs: [Int]) {
        self.url = url
        self.ids = signalIDs
    }

    /// Start connecting. No-op if already running.
    public func start() {
        guard !running else { return }
        launch()
    }

    /// Drop whatever is running and connect again from scratch (fresh transport, backoff reset).
    /// Safe in any state: connecting, connected, waiting, hung, or idle. Atomic on the actor.
    public func restart() {
        teardown()
        launch()
    }

    public func stop() {
        teardown()
        setState(.idle)
    }

    /// True while the client is trying to stay connected (attempting, live, or waiting to retry).
    public var isRunning: Bool { running }

    /// Seconds since the last frame arrived on the current/last connection (nil if none yet).
    public func secondsSinceLastReceive() -> TimeInterval? {
        lastFrameAt.map { Date().timeIntervalSince($0) }
    }

    /// Send a command frame. Returns false if not connected.
    @discardableResult
    public func send(_ frame: Frame) async -> Bool {
        guard state == .connected, let t = transport else { return false }
        return (try? await write(frame, on: t)) != nil
    }

    // MARK: supervisor

    private func launch() {
        backoff.reset()
        generation += 1
        running = true
        lastFrameAt = nil
        beginAttempt(gen: generation)
    }

    private func teardown() {
        generation += 1                 // invalidates every callback from older runs
        attempt += 1
        running = false
        live = false
        bodyTask?.cancel(); bodyTask = nil
        monitorTask?.cancel(); monitorTask = nil
        retryTask?.cancel(); retryTask = nil
        transport?.close()
        transport = nil
        logic.onClose()
    }

    private func isCurrent(_ gen: Int, _ att: Int) -> Bool { running && gen == generation && att == attempt }

    private func beginAttempt(gen: Int) {
        guard running, gen == generation else { return }
        attempt += 1
        let att = attempt
        live = false
        attemptStartedAt = Date()
        lastAlive = attemptStartedAt
        lastPingAt = .distantPast
        logic.onClose()
        setState(.connecting, gen: gen)
        let t = makeTransport()                 // fresh transport (and URLSession) every attempt
        transport = t
        bodyTask = Task { [weak self] in await self?.runBody(t, gen: gen, att: att) }
        monitorTask = Task { [weak self] in
            while !Task.isCancelled {
                let nap = await self?.tickInterval ?? 0.5
                try? await Task.sleep(nanoseconds: UInt64(nap * 1_000_000_000))
                guard !Task.isCancelled, let self else { return }
                if await self.monitorTick(t, gen: gen, att: att) == false { return }
            }
        }
    }

    /// The attempt is over (error, close, or watchdog): drop it and schedule the retry on a timer.
    private func failAttempt(gen: Int, att: Int, error: String) {
        guard isCurrent(gen, att) else { return }
        attempt += 1                            // orphan the old body: its late results are ignored
        live = false
        bodyTask?.cancel(); bodyTask = nil
        monitorTask?.cancel(); monitorTask = nil
        transport?.close()                      // unblocks anything still awaiting the old transport
        transport = nil
        logic.onClose()
        let delay = backoff.next()
        setState(.waiting(retryIn: delay, lastError: error), gen: gen)
        retryTask?.cancel()
        retryTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled else { return }
            await self?.retryFired(gen: gen)
        }
    }

    private func retryFired(gen: Int) {
        guard running, gen == generation else { return }
        beginAttempt(gen: gen)
    }

    /// Watchdog + heartbeats. Returns false when this monitor should end.
    private func monitorTick(_ t: WebSocketTransport, gen: Int, att: Int) -> Bool {
        guard isCurrent(gen, att) else { return false }
        let now = Date()
        if !live {
            if now.timeIntervalSince(attemptStartedAt) > connectTimeout {
                failAttempt(gen: gen, att: att, error: "Timed out (no response from controller)")
                return false
            }
        } else if now.timeIntervalSince(lastAlive) > silenceTimeout {
            failAttempt(gen: gen, att: att, error: "Timed out (no data from controller)")
            return false
        }
        // Writes never block the monitor: a send that hangs only affects itself; the watchdog above
        // still fires.
        for f in logic.onTick() { fireAndForget(f, on: t, gen: gen, att: att) }
        if live, now.timeIntervalSince(lastPingAt) >= pingInterval {
            lastPingAt = now
            Task { [weak self] in
                do {
                    try await t.ping()
                    await self?.markAlive(gen: gen, att: att)
                } catch {
                    await self?.failAttempt(gen: gen, att: att, error: Self.shortDescription(error))
                }
            }
        }
        return true
    }

    private func markAlive(gen: Int, att: Int) {
        guard isCurrent(gen, att) else { return }
        lastAlive = Date()
    }

    private func fireAndForget(_ f: Frame, on t: WebSocketTransport, gen: Int, att: Int) {
        Task { [weak self] in
            do { try await self?.write(f, on: t) }
            catch { await self?.failAttempt(gen: gen, att: att, error: Self.shortDescription(error)) }
        }
    }

    /// connect → subscribe → read. May block forever inside the transport; only the monitor decides
    /// when an attempt is dead. Never touches shared state for a stale generation/attempt.
    private func runBody(_ t: WebSocketTransport, gen: Int, att: Int) async {
        do {
            try await t.connect(to: url)
            guard isCurrent(gen, att) else { return }
            for f in logic.onOpen(ids: ids) { try await write(f, on: t) }
            while isCurrent(gen, att) {
                let text = try await t.receive()
                guard isCurrent(gen, att) else { return }
                lastAlive = Date(); lastFrameAt = lastAlive
                bytesIn += text.utf8.count
                if !live { live = true; backoff.reset(); setState(.connected, gen: gen) }
                continuation.yield(.frame(outgoing: false, text: text))
                continuation.yield(.traffic(bytesIn: bytesIn, bytesOut: bytesOut))
                guard let f = try? FrameCodec.decode(text) else { continue }
                for out in logic.onReceive(f) { try await write(out, on: t) }
                guard isCurrent(gen, att) else { return }
                if let u = StatusDecoder.decode(f) { continuation.yield(.status(u)) }
            }
        } catch {
            failAttempt(gen: gen, att: att, error: Self.shortDescription(error))
            return
        }
    }

    // MARK: internals

    private func setState(_ s: ConnectionState, gen: Int? = nil) {
        if let gen, gen != generation { return }
        guard s != state else { return }
        state = s
        continuation.yield(.state(s))
    }

    private func write(_ f: Frame, on t: WebSocketTransport) async throws {
        let text = FrameCodec.encode(f)
        try await t.send(text)
        bytesOut += text.utf8.count
        continuation.yield(.frame(outgoing: true, text: text))
        continuation.yield(.traffic(bytesIn: bytesIn, bytesOut: bytesOut))
    }

    static func shortDescription(_ error: Error) -> String {
        let ns = error as NSError
        guard ns.domain == NSURLErrorDomain || error is URLError else { return ns.localizedDescription }
        let code = (error as? URLError)?.errorCode ?? ns.code
        switch code {
        case NSURLErrorTimedOut: return "Timed out (no data from controller)"
        case NSURLErrorCannotConnectToHost: return "Controller refused the connection"
        case NSURLErrorNetworkConnectionLost: return "Connection lost"
        case NSURLErrorNotConnectedToInternet: return "No network (is Tailscale on?)"
        case NSURLErrorCannotFindHost: return "Host not found"
        case NSURLErrorAppTransportSecurityRequiresSecureConnection: return "Blocked by ATS (check Info.plist exceptions)"
        default: return "Network error \(code)"
        }
    }
}
