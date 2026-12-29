import Foundation

/// Live snapshot returned by GET /rover/latest on the read-only Pi Rover API.
public struct RoverLatest: Codable, Equatable, Sendable {
    public let ok: Bool
    public let timestampET: String
    public let timestampISO: String
    public let ageSeconds: Int
    public let stale: Bool
    public let batteryV: Double
    public let roverSocPct: Int
    public let chargeA: Double
    public let pvV: Double
    public let pvA: Double
    public let pvW: Int
    public let stateCode: Int
    public let stateName: String
    public let controllerTempC: Int
    public let batteryTempC: Int
    public let todayMinV: Double
    public let todayMaxV: Double
    public let todayMaxA: Double
    public let todayMaxW: Int
    public let todayAh: Int
    public let todayWh: Int
    public let faultsHex: String
    public let connectS: Double

    enum CodingKeys: String, CodingKey {
        case ok
        case timestampET = "timestamp_et"
        case timestampISO = "timestamp_iso"
        case ageSeconds = "age_seconds"
        case stale
        case batteryV = "battery_v"
        case roverSocPct = "rover_soc_pct"
        case chargeA = "charge_a"
        case pvV = "pv_v"
        case pvA = "pv_a"
        case pvW = "pv_w"
        case stateCode = "state_code"
        case stateName = "state_name"
        case controllerTempC = "controller_temp_c"
        case batteryTempC = "battery_temp_c"
        case todayMinV = "today_min_v"
        case todayMaxV = "today_max_v"
        case todayMaxA = "today_max_a"
        case todayMaxW = "today_max_w"
        case todayAh = "today_ah"
        case todayWh = "today_wh"
        case faultsHex = "faults_hex"
        case connectS = "connect_s"
    }

    public init(
        ok: Bool = true,
        timestampET: String,
        timestampISO: String,
        ageSeconds: Int,
        stale: Bool,
        batteryV: Double,
        roverSocPct: Int,
        chargeA: Double,
        pvV: Double,
        pvA: Double,
        pvW: Int,
        stateCode: Int,
        stateName: String,
        controllerTempC: Int,
        batteryTempC: Int,
        todayMinV: Double,
        todayMaxV: Double,
        todayMaxA: Double,
        todayMaxW: Int,
        todayAh: Int,
        todayWh: Int,
        faultsHex: String,
        connectS: Double
    ) {
        self.ok = ok
        self.timestampET = timestampET
        self.timestampISO = timestampISO
        self.ageSeconds = ageSeconds
        self.stale = stale
        self.batteryV = batteryV
        self.roverSocPct = roverSocPct
        self.chargeA = chargeA
        self.pvV = pvV
        self.pvA = pvA
        self.pvW = pvW
        self.stateCode = stateCode
        self.stateName = stateName
        self.controllerTempC = controllerTempC
        self.batteryTempC = batteryTempC
        self.todayMinV = todayMinV
        self.todayMaxV = todayMaxV
        self.todayMaxA = todayMaxA
        self.todayMaxW = todayMaxW
        self.todayAh = todayAh
        self.todayWh = todayWh
        self.faultsHex = faultsHex
        self.connectS = connectS
    }

    public var timestampDate: Date? {
        RoverDateParsing.parseISO8601(timestampISO)
    }

    public var controllerTempFahrenheit: Int {
        Int((Double(controllerTempC) * 9.0 / 5.0 + 32.0).rounded())
    }

    public func isStale(now: Date = Date(), thresholdSeconds: TimeInterval = 300) -> Bool {
        if stale { return true }
        if let ts = timestampDate {
            return now.timeIntervalSince(ts) > thresholdSeconds
        }
        return Double(ageSeconds) > thresholdSeconds
    }

    public func ageDescription(now: Date = Date()) -> String {
        let elapsed: Int
        if let ts = timestampDate {
            elapsed = max(0, Int(now.timeIntervalSince(ts)))
        } else {
            elapsed = max(0, ageSeconds)
        }
        if elapsed < 10 { return "Just now" }
        if elapsed < 60 { return "\(elapsed)s ago" }
        let minutes = elapsed / 60
        if minutes < 60 { return "\(minutes)m ago" }
        let hours = minutes / 60
        if hours < 24 { return "\(hours)h ago" }
        let days = hours / 24
        return "\(days)d ago"
    }
}

/// Single point in GET /rover/history?hours=24.
public struct RoverHistoryPoint: Codable, Equatable, Sendable, Identifiable {
    public let t: String
    public let pvW: Int
    public let pvV: Double
    public let batteryV: Double
    public let chargeA: Double
    public let stateCode: Int
    public let todayWh: Int

    public var id: String { t }

    enum CodingKeys: String, CodingKey {
        case t
        case pvW = "pv_w"
        case pvV = "pv_v"
        case batteryV = "battery_v"
        case chargeA = "charge_a"
        case stateCode = "state_code"
        case todayWh = "today_wh"
    }

    public init(
        t: String,
        pvW: Int,
        pvV: Double,
        batteryV: Double,
        chargeA: Double,
        stateCode: Int,
        todayWh: Int
    ) {
        self.t = t
        self.pvW = pvW
        self.pvV = pvV
        self.batteryV = batteryV
        self.chargeA = chargeA
        self.stateCode = stateCode
        self.todayWh = todayWh
    }

    public var timestampDate: Date? {
        RoverDateParsing.parseISO8601(t)
    }
}

public struct RoverHistoryResponse: Codable, Equatable, Sendable {
    public let ok: Bool
    public let hours: Int
    public let count: Int
    public let points: [RoverHistoryPoint]
}

/// Thread-safe ISO8601 parser for timestamps like "2026-12-19T07:25:06-05:00".
public enum RoverDateParsing {
    public static func parseISO8601(_ string: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        if let date = formatter.date(from: string) {
            return date
        }
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: string)
    }
}

/// Normalizes user-entered Rover API URLs and builds endpoint URLs.
public enum RoverAPIURL {
    public static func normalize(_ raw: String) -> URL? {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // Xcode .xcconfig treats "//" as a comment, so "http://host:8582" in an xcconfig is
        // silently truncated to "http:". Also accept "http:host:8582" (slashes lost).
        let lower = trimmed.lowercased()
        if lower == "http:" || lower == "https:" || lower == "http://" || lower == "https://" {
            return nil
        }
        if !trimmed.contains("://") {
            for scheme in ["https:", "http:"] where lower.hasPrefix(scheme) {
                trimmed = String(trimmed.dropFirst(scheme.count))
                while trimmed.hasPrefix("/") { trimmed.removeFirst() }
                trimmed = scheme + "//" + trimmed
                break
            }
        }

        let withScheme: String
        if trimmed.contains("://") {
            withScheme = trimmed
        } else {
            withScheme = "http://\(trimmed)"
        }

        guard var components = URLComponents(string: withScheme),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host,
              !host.isEmpty,
              isPlausibleHost(host) else {
            return nil
        }

        // Strip known endpoint suffixes or trailing slashes so base URL stays clean.
        var path = components.path
        for suffix in ["/rover/latest", "/rover/history", "/rover/csv", "/health"] {
            if path.hasSuffix(suffix) {
                path = String(path.dropLast(suffix.count))
                break
            }
        }
        while path.hasSuffix("/") {
            path.removeLast()
        }
        components.path = path
        components.query = nil
        components.fragment = nil
        return components.url
    }

    /// Rejects hosts that can never be a monitor address: bare scheme words ("http", "https",
    /// produced by the xcconfig "//" truncation) and anything without a dot or colon that is not
    /// "localhost" (a single-label LAN name is still allowed only if it is localhost; use an IP).
    static func isPlausibleHost(_ host: String) -> Bool {
        let h = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if h.isEmpty || h == "http" || h == "https" { return false }
        if h == "localhost" { return true }
        return h.contains(".") || h.contains(":")
    }

    /// Picks the Solar / Rover API setting to use: a saved Settings value if it is a usable
    /// address, otherwise the build default (Info.plist). A broken saved value such as the
    /// xcconfig-truncated "http:" never shadows a good build default. Returns "" if neither works.
    public static func resolvedSetting(saved: String?, buildDefault: String) -> String {
        if let saved, normalize(saved) != nil {
            return saved.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if normalize(buildDefault) != nil {
            return buildDefault.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return ""
    }

    public static func shutdownURL(from base: URL) -> URL {
        base.appendingPathComponent("system").appendingPathComponent("shutdown")
    }

    public static func systemStatusURL(from base: URL) -> URL {
        base.appendingPathComponent("system").appendingPathComponent("status")
    }

    public static func latestURL(from base: URL) -> URL {
        base.appendingPathComponent("rover").appendingPathComponent("latest")
    }

    public static func historyURL(from base: URL, hours: Int = 24) -> URL {
        let clamped = max(1, min(168, hours))
        let baseHistory = base.appendingPathComponent("rover").appendingPathComponent("history")
        var components = URLComponents(url: baseHistory, resolvingAgainstBaseURL: false)
        components?.queryItems = [URLQueryItem(name: "hours", value: String(clamped))]
        return components?.url ?? baseHistory
    }
}

/// Metric shown in the 24-hour Rover sparkline.
public enum RoverSparklineMetric: String, CaseIterable, Sendable, Identifiable {
    case solarWatts
    case batteryVoltage

    public var id: String { rawValue }

    public var shortLabel: String {
        switch self {
        case .solarWatts: return "Solar W"
        case .batteryVoltage: return "Battery V"
        }
    }

    public func value(for point: RoverHistoryPoint) -> Double {
        switch self {
        case .solarWatts: return Double(point.pvW)
        case .batteryVoltage: return point.batteryV
        }
    }
}

public struct RoverSparklineNormalizedPoint: Equatable, Sendable {
    public let x: Double  // 0.0 ... 1.0
    public let y: Double  // 0.0 (bottom) ... 1.0 (top)

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

public struct RoverSparklineSeries: Equatable, Sendable {
    public let points: [RoverSparklineNormalizedPoint]
    public let minValue: Double
    public let maxValue: Double
    public let latestValue: Double?

    public init(
        points: [RoverSparklineNormalizedPoint],
        minValue: Double,
        maxValue: Double,
        latestValue: Double?
    ) {
        self.points = points
        self.minValue = minValue
        self.maxValue = maxValue
        self.latestValue = latestValue
    }

    /// Normalizes history points into [0, 1] x [0, 1] coordinates for Canvas/Path rendering.
    public static func build(from history: [RoverHistoryPoint], metric: RoverSparklineMetric) -> RoverSparklineSeries {
        guard !history.isEmpty else {
            return RoverSparklineSeries(points: [], minValue: 0, maxValue: 0, latestValue: nil)
        }
        let values = history.map { metric.value(for: $0) }
        guard let rawMin = values.min(), let rawMax = values.max() else {
            return RoverSparklineSeries(points: [], minValue: 0, maxValue: 0, latestValue: nil)
        }

        // For solar watts, anchor floor at 0 so low watts don't look artificially tall.
        let floorMin = metric == .solarWatts ? min(0.0, rawMin) : rawMin
        let span = rawMax - floorMin
        let count = values.count

        let normalized: [RoverSparklineNormalizedPoint] = values.enumerated().map { idx, val in
            let x = count == 1 ? 0.5 : Double(idx) / Double(count - 1)
            let y: Double
            if span <= 1e-9 {
                // Flat series: keep solar 0W on the bottom baseline, battery voltage centered.
                y = (metric == .solarWatts && rawMax == 0) ? 0.0 : 0.5
            } else {
                y = (val - floorMin) / span
            }
            return RoverSparklineNormalizedPoint(x: x, y: min(max(y, 0.0), 1.0))
        }

        return RoverSparklineSeries(
            points: normalized,
            minValue: rawMin,
            maxValue: rawMax,
            latestValue: values.last
        )
    }
}

/// Shared Solar card / Home Power solar wording and mode-pill tones.
public enum RoverSolarBadgeTone: Equatable, Sendable {
    case green
    case blue
    case orange
    case secondary
}

public struct RoverSolarBadge: Equatable, Sendable {
    public var label: String
    public var tone: RoverSolarBadgeTone

    public init(label: String, tone: RoverSolarBadgeTone) {
        self.label = label
        self.tone = tone
    }
}

/// Compact Home Power solar readout. Nil means hide the section.
public struct RoverHomeSolarReading: Equatable, Sendable {
    public var wattsText: String
    public var detailText: String
    public var badge: RoverSolarBadge

    public init(wattsText: String, detailText: String, badge: RoverSolarBadge) {
        self.wattsText = wattsText
        self.detailText = detailText
        self.badge = badge
    }
}

public enum RoverSolarPresentation {
    public static func wattsText(pvW: Int) -> String { "\(pvW) W" }

    public static func detailText(pvV: Double, pvA: Double) -> String {
        String(format: "%.1fV · %.1fA", pvV, pvA)
    }

    /// Same labels and tones as the Systems Solar card.
    public static func badge(latest: RoverLatest, isOffline: Bool, isStale: Bool) -> RoverSolarBadge {
        if isOffline { return RoverSolarBadge(label: "Offline", tone: .orange) }
        if isStale { return RoverSolarBadge(label: "Stale", tone: .orange) }
        switch latest.stateCode {
        case 2, 3, 4:
            return RoverSolarBadge(label: latest.stateName, tone: .green)
        case 5, 6:
            return RoverSolarBadge(label: latest.stateName, tone: .blue)
        case 0:
            return RoverSolarBadge(label: latest.stateName, tone: .secondary)
        default:
            return RoverSolarBadge(label: latest.stateName, tone: .orange)
        }
    }

    /// Home Power solar block. Hidden when the Pi has never returned a reading, so
    /// EmpirBus controls stay independent of the optional solar monitor.
    public static func homeReading(from state: RoverState, now: Date = Date()) -> RoverHomeSolarReading? {
        guard let latest = state.latest else { return nil }
        let offline: Bool
        if case .offline = state { offline = true } else { offline = false }
        return RoverHomeSolarReading(
            wattsText: wattsText(pvW: latest.pvW),
            detailText: detailText(pvV: latest.pvV, pvA: latest.pvA),
            badge: badge(latest: latest, isOffline: offline, isStale: latest.isStale(now: now))
        )
    }
}

/// Builds and interprets the graceful Pi shutdown request (POST /system/shutdown).
public enum PiShutdownRequest {
    public struct Built: Equatable, Sendable {
        public let url: URL
        public let method: String
        public let contentType: String
        public let body: Data
    }

    /// JSON body the Pi requires before it will shut down.
    public static let bodyJSON = #"{"confirm":"shutdown"}"#

    public static func build(baseURL: URL) -> Built {
        Built(
            url: RoverAPIURL.shutdownURL(from: baseURL),
            method: "POST",
            contentType: "application/json",
            body: Data(bodyJSON.utf8)
        )
    }

    private struct Reply: Decodable {
        let ok: Bool?
        let status: String?
        let error: String?
    }

    public static func interpret(status: Int, data: Data) -> PiShutdownResult {
        let reply = try? JSONDecoder().decode(Reply.self, from: data)
        if status == 202, reply?.ok ?? true {
            return .accepted
        }
        switch status {
        case 404, 405, 501:
            return .failed("Pi logger needs the shutdown update")
        case 503:
            return .failed("Pi isn't set up to shut down yet")
        case 0:
            return .failed("Pi logger not reachable")
        default:
            return .failed("Pi declined shutdown (HTTP \(status))")
        }
    }
}
