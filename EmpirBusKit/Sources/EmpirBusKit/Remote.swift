import Foundation

// MARK: - One-shot session (Shortcuts / App Intents)

public enum RemoteError: Error, Equatable, CustomStringConvertible, Sendable {
    case badHost(String)
    case unreachable(String)
    case notConnected
    case noReading(String)

    public var description: String {
        switch self {
        case .badHost(let h): return "The controller address \"\(h)\" isn't valid. Check RV Remote ▸ More ▸ Settings."
        case .unreachable(let why): return "Can't reach the RV controller (\(why)). Is Tailscale on?"
        case .notConnected: return "Lost the connection to the RV controller before the command was sent."
        case .noReading(let what): return "The RV controller didn't report \(what)."
        }
    }
}

/// Short-lived connection for Shortcuts: connect, subscribe to just the channels needed,
/// read status, send, disconnect. Uses the same `EmpirBusClient` (bootstrap, heartbeats,
/// command frames) as the app; nothing stays open after `close()`.
public actor RemoteSession {
    private let client: EmpirBusClient
    private var states: [Int: ChannelState] = [:]
    private var connection: ConnectionState = .idle
    private var pump: Task<Void, Never>?

    public init(wsURL: URL, ids: [Int],
                makeTransport: @escaping @Sendable () -> WebSocketTransport = { URLSessionWebSocketTransport() }) {
        client = EmpirBusClient(url: wsURL, signalIDs: ids, makeTransport: makeTransport)
    }

    /// Throws `RemoteError.unreachable` on the first failed attempt or after `timeout`
    /// (no retry loop: a Shortcut should fail fast with a clear message).
    public func connect(timeout: TimeInterval = 10) async throws {
        let c = client
        pump = Task { [weak self] in
            for await e in c.events { await self?.handle(e) }
        }
        await c.start()
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            switch connection {
            case .connected: return
            case .waiting(_, let err):
                await close()
                throw RemoteError.unreachable(err)
            default: break
            }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        await close()
        throw RemoteError.unreachable("no answer within \(Int(timeout)) s")
    }

    private func handle(_ e: ClientEvent) {
        switch e {
        case .state(let s): connection = s
        case .status(let u):
            var st = states[u.id] ?? ChannelState(id: u.id)
            st.apply(u)
            states[u.id] = st
        default: break
        }
    }

    /// Wait until every id has reported once (the controller sends a full dump right after
    /// subscribing) or the timeout passes. Returns what arrived.
    @discardableResult
    public func waitForStatus(_ ids: [Int], timeout: TimeInterval = 4) async -> [Int: ChannelState] {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline, !ids.allSatisfy({ states[$0] != nil }) {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        return states
    }

    /// Let status settle after a command (e.g. read the lights after All On).
    public func settle(_ seconds: TimeInterval) async -> [Int: ChannelState] {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9))
        return states
    }

    public var snapshot: [Int: ChannelState] { states }

    /// Frames one at a time, `gap` apart (press → release uses 150 ms, as the app does).
    public func send(_ frames: [Frame], gap: TimeInterval = 0.15) async throws {
        for (i, f) in frames.enumerated() {
            if i > 0 { try? await Task.sleep(nanoseconds: UInt64(gap * 1e9)) }
            guard await client.send(f) else { throw RemoteError.notConnected }
        }
    }

    public func close() async {
        await client.stop()
        pump?.cancel()
        pump = nil
    }
}

// MARK: - Command frames (same rules as AppModel)

public enum RemoteCommands {
    /// Buttons ("All Interior ON/OFF"): toggle family -> single action 3; momentary -> press + release.
    public static func tap(_ id: Int, family: ChannelFamily?) -> [Frame] {
        family == .toggle ? [Commands.toggleAction(id)]
                          : [Commands.momentary(id, pressed: true), Commands.momentary(id, pressed: false)]
    }

    /// Switches (water pump): momentary -> one press only if the state differs (one press
    /// toggles); toggle -> action 3 / 5.
    public static func setSwitch(_ id: Int, on: Bool, state: ChannelState?, family: ChannelFamily?) -> [Frame] {
        if family == .momentary || (family == nil && state?.family == .momentary) {
            if state?.on == on { return [] }
            return [Commands.momentary(id, pressed: true), Commands.momentary(id, pressed: false)]
        }
        return [Commands.toggle(id, on: on)]
    }
}

// MARK: - Motor memory shared by the app and Shortcuts

/// "Started by the app in the last 2 minutes", persisted so a Shortcut run of "Extend
/// awning" followed by a second run (or a tap in the app) stops it, as tap-again does.
public struct MotorMemory {
    public static let window: TimeInterval = 120
    private let defaults: UserDefaults
    private let key = "motorLastStarted"

    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    public func record(item: Int, channel: Int?, at date: Date = Date()) {
        var d = defaults.dictionary(forKey: key) as? [String: [Double]] ?? [:]
        if let channel { d[String(item)] = [Double(channel), date.timeIntervalSince1970] }
        else { d[String(item)] = nil }
        defaults.set(d, forKey: key)
    }

    public func recent(item: Int, now: Date = Date()) -> Int? {
        guard let d = defaults.dictionary(forKey: key) as? [String: [Double]], let v = d[String(item)], v.count == 2,
              now.timeIntervalSince1970 - v[1] < Self.window else { return nil }
        return Int(v[0])
    }
}

// MARK: - Status snapshot

/// Timberline state from real status only (capture 2026-11-30): mode = feedback 82 Diesel /
/// 83 Electric / 84 Both (81 Off); working = 115 Burner On, 116 Element On. (117 Burner
/// Standby is deliberately not shown.) Command channels 77–80 are toggle family and can
/// latch, so they never decide running. Channel 90 is 30 A shore availability: Electric and
/// Diesel + Electric still run off shore (the heater burns diesel until 30 A is present).
public struct TimberlineStatus: Equatable, Sendable {
    public var mode: String?          // "Diesel", "Electric", "Diesel + Electric"
    public var activity: String?      // "Burner on", "Element on"
    public var extras: [String]       // "Heater", "Hot water priority"
    /// "Burns diesel until on 30 A" when Electric / Diesel + Electric is active and 90 is unavailable.
    public var hint: String?
    public var working: Bool { activity == "Burner on" || activity == "Element on" }
    /// e.g. "Timberline · Diesel · Burner on"
    public var summary: String { (["Timberline"] + [mode, activity, hint].compactMap { $0 }).joined(separator: " · ") }

    /// nil when off (81) and nothing is burning or heating.
    public static func from(states: [Int: ChannelState], dashboard: [String: Int]) -> TimberlineStatus? {
        func lit(_ key: String) -> Bool {
            guard let id = dashboard[key], let st = states[id] else { return false }
            return st.on == true && !st.unavailable
        }
        // Mode feedback 81–84: the on-bit is the running state. Do not require 90, and do
        // not read command channels 77–80.
        func modeOn(_ key: String) -> Bool {
            guard let id = dashboard[key], let st = states[id] else { return false }
            return st.on == true
        }
        let mode: String? = modeOn("timberlineBoth") ? "Diesel + Electric"
            : modeOn("timberlineElectric") ? "Electric"
            : modeOn("timberlineDiesel") ? "Diesel" : nil
        let activity: String? = lit("timberlineBurnerOn") ? "Burner on"
            : lit("timberlineElementOn") ? "Element on"
            : nil
        guard mode != nil || activity != nil else { return nil }
        var extras: [String] = []
        if lit("timberlineZone1") { extras.append("Heater") }
        if lit("timberlineHotWater") { extras.append("Hot water priority") }
        let electricMode = mode == "Electric" || mode == "Diesel + Electric"
        let shoreElectricUnavailable = dashboard["timberlineElectricAvailable"].flatMap { states[$0] }?.unavailable == true
        let hint = (electricMode && shoreElectricUnavailable) ? "Burns diesel until on 30 A" : nil
        return TimberlineStatus(mode: mode, activity: activity, extras: extras, hint: hint)
    }
}

extension CoachProfile {
    /// Interior lights (Lights tab sections marked `interior`): (id, role, paired button).
    public var interiorLights: [(id: Int, role: ChannelRole, pair: Int?)] {
        tabs.filter { $0.id == "lights" }.flatMap(\.sections).filter { $0.interior == true }
            .flatMap(\.channels).filter { $0.role == .switch || $0.role == .dimmer }
            .map { ($0.id, $0.role, $0.pair) }
    }

    /// Master Blinds (the all-blinds pair): (up, down).
    public var masterBlinds: (up: Int, down: Int)? {
        for t in tabs { for s in t.sections { for c in s.channels where c.master == true {
            if let p = c.pair { return (c.id, p) }
        } } }
        return nil
    }

    private var optionOf: [Int: Int] {
        var m: [Int: Int] = [:]
        for (opt, ids) in optionGates ?? [:] { for id in ids { m[id] = Int(opt) } }
        return m
    }

    /// Every channel the status snapshot reads (subscribe list for a Shortcut).
    public var statusChannelIDs: [Int] {
        var s = Set((dashboard ?? [:]).values)
        let opts = optionOf
        for l in interiorLights {
            s.insert(l.id); if let p = l.pair { s.insert(p) }
            if let o = opts[l.id] { s.insert(o) }
        }
        return s.sorted()
    }

    /// Interior lights that are actually on: switches by their own bit, dimmers by their
    /// paired button (channels 1/2 never report on). Skips not-installed / unavailable ones.
    public func interiorLightsOn(states: [Int: ChannelState]) -> Int? {
        let opts = optionOf
        var any = false, count = 0
        for l in interiorLights {
            if let o = opts[l.id], states[o]?.on == false { continue }
            guard let st = states[l.id], !st.unavailable else { continue }
            any = true
            let on = l.role == .dimmer ? (l.pair.flatMap { states[$0]?.on } ?? st.on) : st.on
            if on == true { count += 1 }
        }
        return any ? count : nil
    }
}

/// Typed status for Shortcuts (numbers / booleans usable in If conditions) plus a sentence.
public struct RVStatus: Equatable, Sendable {
    public var insideCelsius: Double?
    public var stateOfCharge: Double?
    public var batteryVoltage: Double?
    public var timberline: TimberlineStatus?
    public var interiorLightsOn: Int?
    public var waterPumpOn: Bool?

    public init(insideCelsius: Double? = nil, stateOfCharge: Double? = nil, batteryVoltage: Double? = nil,
                timberline: TimberlineStatus? = nil, interiorLightsOn: Int? = nil, waterPumpOn: Bool? = nil) {
        self.insideCelsius = insideCelsius; self.stateOfCharge = stateOfCharge; self.batteryVoltage = batteryVoltage
        self.timberline = timberline; self.interiorLightsOn = interiorLightsOn; self.waterPumpOn = waterPumpOn
    }

    public static func from(states: [Int: ChannelState], profile: CoachProfile) -> RVStatus {
        let dash = profile.dashboard ?? [:]
        func num(_ key: String, _ type: Int) -> Double? {
            guard let id = dash[key], let st = states[id] else { return nil }
            return st.converted(fallbackType: type)
        }
        let pump = dash["waterPump"].flatMap { id in states[id].flatMap { $0.unavailable ? nil : $0.on } }
        return RVStatus(insideCelsius: num("interiorTemp", 22), stateOfCharge: num("soc", 14),
                        batteryVoltage: num("batteryVoltage", 27),
                        timberline: TimberlineStatus.from(states: states, dashboard: dash),
                        interiorLightsOn: profile.interiorLightsOn(states: states), waterPumpOn: pump)
    }

    public func inside(_ unit: TemperatureUnit) -> Double? {
        guard let c = insideCelsius else { return nil }
        return unit == .fahrenheit ? ValueFormatter.celsiusToFahrenheit(c) : c
    }

    /// e.g. "Inside 65.7 °F · Battery 100 % (53.9 V) · Timberline · Diesel · Lights: 3 on · Pump off"
    public func summary(_ unit: TemperatureUnit = .fahrenheit) -> String {
        var parts: [String] = []
        if let t = inside(unit) { parts.append(String(format: "Inside %.1f %@", t, unit == .fahrenheit ? "°F" : "°C")) }
        if let s = stateOfCharge {
            parts.append(batteryVoltage.map { String(format: "Battery %.0f %% (%.1f V)", s, $0) } ?? String(format: "Battery %.0f %%", s))
        } else if let v = batteryVoltage { parts.append(String(format: "Battery %.1f V", v)) }
        parts.append(timberline?.summary ?? "Timberline off")
        if let n = interiorLightsOn { parts.append(n == 0 ? "Lights off" : "Lights: \(n) on") }
        if let p = waterPumpOn { parts.append(p ? "Pump on" : "Pump off") }
        return parts.joined(separator: " · ")
    }
}
