import Foundation

public enum TemperatureUnit: String, Codable, Sendable, CaseIterable { case fahrenheit, celsius }

/// Converts scalar raw values using the value-type byte from the status frame
/// (falls back to signal-info `dataItemFormatType`).
/// Confirmed (Garmin client source map): 22 milli-Kelvin, 14 percent x1000, 6 milli-amps.
/// Capture 2026-11-30 (48 V Lithionics bank 53.9 V, shore 123 V / 60 Hz, tanks, SOC):
/// 27 milli-volts and 11 frequency x1000 confirmed; 23 = milliseconds, 24 = seconds
/// (both agree with the hours/minutes channels). Format-0 channels are scaled per
/// channel by the profile's `units` table (see `ProfileUnit`), else shown raw.
/// Format 19 Engine RPM (channel 104) is rpm ×1000 on the wire (engine-on capture:
/// raw 716250–729875 = 716–730 rpm at idle).
public enum ValueFormatter {
    /// Below this (−100 °C) a milli-Kelvin reading is a placeholder, e.g. the Timberline
    /// water temperatures report 3732 (3.7 K) when the heater has no reading.
    public static let minValidMilliKelvin: Int32 = 173_150

    public static func isValid(raw: Int32, type: Int) -> Bool {
        !(type == 22 && raw < minValidMilliKelvin)
    }

    public static func value(raw: Int32, type: Int) -> Double? {
        guard isValid(raw: raw, type: type) else { return nil }
        switch type {
        case 22: return Double(raw) / 1000.0 - 273.15        // °C
        case 23: return Double(raw) / 1000.0                  // seconds (from ms)
        case 24: return Double(raw)                           // seconds
        case 14, 6, 27, 11, 19: return Double(raw) / 1000.0
        default: return nil
        }
    }

    public static func celsiusToFahrenheit(_ c: Double) -> Double { c * 9.0 / 5.0 + 32.0 }

    /// "9d 11h 20m", "2d 5h 13m", "45m". Drops zero units; "—" if invalid.
    public static func duration(seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "—" }
        let total = Int((seconds / 60).rounded())
        let days = total / (24 * 60)
        let hours = (total % (24 * 60)) / 60
        let minutes = total % 60
        var parts: [String] = []
        if days > 0 { parts.append("\(days)d") }
        if hours > 0 { parts.append("\(hours)h") }
        if minutes > 0 { parts.append("\(minutes)m") }
        return parts.isEmpty ? "0m" : parts.joined(separator: " ")
    }

    public static func format(raw: Int32, type: Int, temperature: TemperatureUnit = .fahrenheit) -> String {
        guard isValid(raw: raw, type: type) else { return "—" }
        switch type {
        case 22:
            let c = Double(raw) / 1000.0 - 273.15
            return temperature == .fahrenheit
                ? String(format: "%.1f °F", celsiusToFahrenheit(c))
                : String(format: "%.1f °C", c)
        case 14: return String(format: "%.0f %%", Double(raw) / 1000.0)
        case 6: return String(format: "%.1f A", Double(raw) / 1000.0)
        case 27: return String(format: "%.2f V", Double(raw) / 1000.0)
        case 11: return String(format: "%.1f Hz", Double(raw) / 1000.0)
        case 19: return "\(Int((Double(raw) / 1000.0).rounded())) rpm"
        case 23: return duration(seconds: Double(raw) / 1000.0)    // ms (2026-11-30: agrees with 226 s)
        case 24: return duration(seconds: Double(raw))             // s
        default: return "\(raw)"
        }
    }
}

extension ChannelState {
    /// Converted numeric value (°C for temperatures, % for percent, V, A) or nil if
    /// unknown / unscaled. Uses the frame's value type, falling back to the catalogue's.
    public func converted(fallbackType: Int, now: Date = Date(), grace: TimeInterval = ChannelState.unavailableHideGrace) -> Double? {
        guard let raw = rawValue, !isEffectivelyUnavailable(now: now, grace: grace) else { return nil }
        return ValueFormatter.value(raw: raw, type: valueType ?? fallbackType)
    }

    public func formatted(fallbackType: Int, temperature: TemperatureUnit = .fahrenheit, now: Date = Date(), grace: TimeInterval = ChannelState.unavailableHideGrace) -> String? {
        guard let raw = rawValue, !isEffectivelyUnavailable(now: now, grace: grace) else { return nil }
        return ValueFormatter.format(raw: raw, type: valueType ?? fallbackType, temperature: temperature)
    }

    /// true when the value has a known scaling (not shown as a raw integer)
    public func hasKnownUnit(fallbackType: Int) -> Bool {
        [22, 14, 6, 27, 11, 19, 23, 24].contains(valueType ?? fallbackType)
    }
}

extension ProfileUnit {
    /// nil = no reading (invalid sentinel)
    public func value(raw: Int32) -> Double? {
        if invalid?.contains(raw) == true { return nil }
        return Double(raw) / scale
    }

    /// Converted for temperatures: returns (value, unit) in the user's unit.
    public func display(raw: Int32, temperature: TemperatureUnit) -> (Double, String)? {
        guard var v = value(raw: raw) else { return nil }
        var u = unit
        if unit == "°F" && temperature == .celsius { v = (v - 32) * 5 / 9; u = "°C" }
        if unit == "°C" && temperature == .fahrenheit { v = ValueFormatter.celsiusToFahrenheit(v); u = "°F" }
        return (v, u)
    }

    public func format(raw: Int32, temperature: TemperatureUnit = .fahrenheit) -> String {
        guard let (v, u) = display(raw: raw, temperature: temperature) else { return "—" }
        if unit == "h" { return ValueFormatter.duration(seconds: v * 3600) }
        if unit == "min" { return ValueFormatter.duration(seconds: v * 60) }
        let d = decimals ?? ((unit == "°F" || unit == "°C") ? (temperature == .fahrenheit ? 0 : 1) : 0)
        let n = String(format: "%.\(d)f", v)
        if u.isEmpty { return n }
        return u.hasPrefix("°") || u == "%" ? "\(n) \(u)" : "\(n) \(u)"
    }
}


/// Home Power card: shore voltage, plus the shore current limit (channel 237) when connected.
public enum ShorePowerDisplay {
    /// Line voltage above this means shore is connected (about 123 V in the Nov 30 capture).
    public static let connectedThreshold: Double = 60

    /// Home Power Shore row: on, off (running on battery), or no reading yet.
    public enum Status: Equatable, Sendable {
        case unknown
        case disconnected
        case connected
    }

    /// Classify ATS Line 1 Voltage (251) for the Home Power card.
    /// A usable converted reading wins. If that reading is missing because 251 is
    /// unavailable, a stored raw of 0 V / under the threshold still counts as
    /// disconnected so the card does not show a dash for "not on shore". No state
    /// and no raw value stay unknown.
    public static func status(convertedVoltage: Double?, raw: Int32? = nil, valueType: Int? = nil) -> Status {
        if let v = convertedVoltage {
            return v > connectedThreshold ? .connected : .disconnected
        }
        if let raw, let v = ValueFormatter.value(raw: raw, type: valueType ?? 27), v <= connectedThreshold {
            return .disconnected
        }
        return .unknown
    }

    /// "123 V · 15 A limit" when connected and 237 has a value; "123 V" if the limit is unknown;
    /// "Off" when not connected; "—" when there is no voltage reading.
    public static func line(voltage: Double?, limitAmps: Double?, raw: Int32? = nil, valueType: Int? = nil) -> String {
        switch status(convertedVoltage: voltage, raw: raw, valueType: valueType) {
        case .unknown: return "—"
        case .disconnected: return "Off"
        case .connected:
            guard let v = voltage else { return "—" }
            let volts = String(format: "%.0f V", v)
            guard let a = limitAmps else { return volts }
            let amps = abs(a - a.rounded()) < 0.05 ? String(format: "%.0f A", a) : String(format: "%.1f A", a)
            return "\(volts) · \(amps) limit"
        }
    }
}


/// Whether shore power is present, from ATS Line 1 Voltage (channel 251). This is the
/// same reading the Home Power card uses. Hysteresis avoids chatter around the 60 V
/// threshold; a missing sample keeps the previous decision so a 0x80 flap on 251
/// does not blink the charger AC Input rows.
public enum ShorePresence {
    public static let connectThreshold: Double = ShorePowerDisplay.connectedThreshold
    public static let disconnectThreshold: Double = 30

    public static func isPresent(voltage: Double?, previously: Bool) -> Bool {
        guard let v = voltage else { return previously }
        if previously { return v > disconnectThreshold }
        return v > connectThreshold
    }
}
