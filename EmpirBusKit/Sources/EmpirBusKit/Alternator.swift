import Foundation

/// Garmin-only secondary-alternator readings for this coach.
///
/// Live engine-on capture (ARCO Zeus on Garmin NMEA 2000):
/// - Channel 104 Engine RPM is format 19, scaled ×1000 on the wire
///   (raw 716250–729875 = 716–730 rpm at idle; 0 or unavailable when the engine is off).
/// - Channels 105 Charge Current and 106 Charge Voltage stayed at placeholder
///   values (1059.9 A / 2634.2 V) even while the engine was running and charging.
///   Those two channels are never trusted or displayed.
/// - House battery current (219) and voltage (218) showed live net charging
///   (+37.5 A to +44.6 A at 53.6 V, about 2.0–2.4 kW into the 51.2 V bank).
public enum AlternatorRunState: String, Equatable, Sendable {
    /// Engine RPM > 0, shore unplugged, and net house-battery current is positive.
    case charging
    /// Engine RPM > 0, but shore is also connected or the house bank is not net charging.
    case running
    /// Engine RPM is a live 0.
    case engineOff
    /// Engine RPM is missing or unavailable.
    case standby
}

/// Net house-battery flow while the engine is running.
public enum AlternatorBatteryFlow: String, Equatable, Sendable {
    case charge
    case draw
    case idle
    case unknown
}

public struct AlternatorSnapshot: Equatable, Sendable {
    public static let engineRPMChannel = 104
    public static let untrustedChargeCurrentChannel = 105
    public static let untrustedChargeVoltageChannel = 106
    public static let houseVoltageChannel = 218
    public static let houseCurrentChannel = 219
    public static let housePowerChannel = 225

    /// Format-19 RPM is rpm × 1000 on the wire.
    public static let rpmScale: Double = 1000
    /// Highest plausible engine speed after scaling.
    public static let maxPlausibleRPM: Double = 8000
    /// 51.2 V house bank: reject the 2634.2 V regulator placeholder and other junk.
    public static let minHouseVoltage: Double = 20
    public static let maxHouseVoltage: Double = 80
    /// House-bank current beyond this is treated as a placeholder (105 reported 1059.9 A).
    public static let maxHouseCurrentA: Double = 400
    public static let maxHousePowerW: Double = 25_000
    /// Deadband so a few tenths of an amp does not flip Charging / draw.
    public static let currentDeadbandA: Double = 0.5

    /// Observed unused placeholders on channels 105 / 106.
    public static let placeholderChargeCurrentA: Double = 1059.9
    public static let placeholderChargeVoltageV: Double = 2634.2

    public var state: AlternatorRunState
    public var rpm: Double?
    public var houseVoltage: Double?
    public var houseCurrent: Double?
    /// Net house-battery power in watts (positive = into the bank).
    public var housePowerW: Double?
    public var shorePresent: Bool
    public var flow: AlternatorBatteryFlow

    public var engineRunning: Bool { state == .charging || state == .running }

    public var statusLabel: String {
        switch state {
        case .charging: return "Charging"
        case .running: return "Running"
        case .engineOff: return "Engine Off"
        case .standby: return "Standby"
        }
    }

    public var rpmText: String { Self.formatRPM(rpm) }

    public var powerText: String { Self.formatPower(housePowerW) }

    public var currentText: String { Self.formatCurrent(houseCurrent) }

    public var flowLabel: String {
        switch flow {
        case .charge: return "Net charge"
        case .draw: return "Net draw"
        case .idle: return "Net idle"
        case .unknown: return "Net battery"
        }
    }

    /// Shown when the engine is running. Shore + engine means net battery flow
    /// can include the MultiPlus charger, so the status stays "Running".
    public var detailCaption: String? {
        guard engineRunning else { return nil }
        if shorePresent { return "Engine running · Shore connected" }
        return "House battery net"
    }

    public init(
        state: AlternatorRunState,
        rpm: Double?,
        houseVoltage: Double?,
        houseCurrent: Double?,
        housePowerW: Double?,
        shorePresent: Bool,
        flow: AlternatorBatteryFlow
    ) {
        self.state = state
        self.rpm = rpm
        self.houseVoltage = houseVoltage
        self.houseCurrent = houseCurrent
        self.housePowerW = housePowerW
        self.shorePresent = shorePresent
        self.flow = flow
    }

    /// Build a snapshot from live Garmin channel states. Never reads 105/106.
    public static func from(
        states: [Int: ChannelState],
        dashboard: [String: Int] = [:],
        shorePresent: Bool,
        now: Date = Date()
    ) -> AlternatorSnapshot {
        let rpmID = dashboard["engineRPM"] ?? engineRPMChannel
        let voltageID = dashboard["batteryVoltage"] ?? houseVoltageChannel
        let currentID = dashboard["batteryCurrent"] ?? houseCurrentChannel
        let powerID = dashboard["batteryPower"] ?? housePowerChannel

        let rpm = engineRPM(from: states[rpmID], now: now)
        let voltage = houseVoltage(from: states[voltageID], now: now)
        let current = houseCurrent(from: states[currentID], now: now)
        let reportedPower = housePower(from: states[powerID], now: now)
        return assemble(
            rpm: rpm,
            houseVoltage: voltage,
            houseCurrent: current,
            reportedPowerW: reportedPower,
            shorePresent: shorePresent
        )
    }

    /// Assemble from already-converted Garmin values (used by AppModel and tests).
    public static func assemble(
        rpm: Double?,
        houseVoltage: Double?,
        houseCurrent: Double?,
        reportedPowerW: Double?,
        shorePresent: Bool
    ) -> AlternatorSnapshot {
        let voltage = filteredHouseVoltage(houseVoltage)
        let current = filteredHouseCurrent(houseCurrent)
        let power = netHousePowerW(voltage: voltage, current: current, reportedPowerW: reportedPowerW)
        let flow = batteryFlow(current: current)
        let state = runState(rpm: rpm, houseCurrent: current, shorePresent: shorePresent)
        return AlternatorSnapshot(
            state: state,
            rpm: rpm.flatMap(filteredRPM),
            houseVoltage: voltage,
            houseCurrent: current,
            housePowerW: power,
            shorePresent: shorePresent,
            flow: flow
        )
    }

    public static func runState(rpm: Double?, houseCurrent: Double?, shorePresent: Bool) -> AlternatorRunState {
        guard let rpm = rpm.flatMap(filteredRPM) else { return .standby }
        guard rpm > 0 else { return .engineOff }
        if shorePresent { return .running }
        if let current = filteredHouseCurrent(houseCurrent), current > currentDeadbandA {
            return .charging
        }
        return .running
    }

    public static func batteryFlow(current: Double?) -> AlternatorBatteryFlow {
        guard let current = filteredHouseCurrent(current) else { return .unknown }
        if current > currentDeadbandA { return .charge }
        if current < -currentDeadbandA { return .draw }
        return .idle
    }

    // MARK: parsing / scaling / placeholders

    /// Channel 104 raw → rpm. `nil` when unavailable, negative, or implausible.
    public static func engineRPM(raw: Int32?, unavailable: Bool) -> Double? {
        guard !unavailable, let raw else { return nil }
        return filteredRPM(Double(raw) / rpmScale)
    }

    public static func engineRPM(from state: ChannelState?, now: Date = Date()) -> Double? {
        guard let state, let raw = state.rawValue else { return nil }
        if state.isEffectivelyUnavailable(now: now) { return nil }
        return engineRPM(raw: raw, unavailable: false)
    }

    public static func filteredRPM(_ rpm: Double?) -> Double? {
        guard let rpm, rpm.isFinite, rpm >= 0, rpm <= maxPlausibleRPM else { return nil }
        return rpm
    }

    /// Convert a type-6 / type-27 style already-scaled reading, or a raw Garmin integer.
    public static func houseVoltage(from state: ChannelState?, now: Date = Date()) -> Double? {
        filteredHouseVoltage(converted(state, fallbackType: 27, unitScale: nil, now: now))
    }

    public static func houseCurrent(from state: ChannelState?, now: Date = Date()) -> Double? {
        filteredHouseCurrent(converted(state, fallbackType: 6, unitScale: nil, now: now))
    }

    /// Channel 225 is format 0, scaled ÷1000 to watts.
    public static func housePower(from state: ChannelState?, now: Date = Date()) -> Double? {
        filteredHousePower(converted(state, fallbackType: 0, unitScale: 1000, now: now))
    }

    public static func filteredHouseVoltage(_ volts: Double?) -> Double? {
        guard let volts, volts.isFinite else { return nil }
        if isPlaceholderChargeVoltage(volts) { return nil }
        guard volts >= minHouseVoltage, volts <= maxHouseVoltage else { return nil }
        return volts
    }

    public static func filteredHouseCurrent(_ amps: Double?) -> Double? {
        guard let amps, amps.isFinite else { return nil }
        if isPlaceholderChargeCurrent(amps) { return nil }
        guard abs(amps) <= maxHouseCurrentA else { return nil }
        return amps
    }

    public static func filteredHousePower(_ watts: Double?) -> Double? {
        guard let watts, watts.isFinite, abs(watts) <= maxHousePowerW else { return nil }
        return watts
    }

    /// Channels 105 / 106 are never a usable regulator reading on this coach.
    public static func trustedRegulatorCharge(currentA: Double?, voltageV: Double?) -> (currentA: Double, voltageV: Double)? {
        _ = currentA
        _ = voltageV
        return nil
    }

    public static func isPlaceholderChargeCurrent(_ amps: Double) -> Bool {
        abs(amps - placeholderChargeCurrentA) < 0.15 || abs(amps) > maxHouseCurrentA
    }

    public static func isPlaceholderChargeVoltage(_ volts: Double) -> Bool {
        abs(volts - placeholderChargeVoltageV) < 0.15 || volts > maxHouseVoltage
    }

    /// Prefer V × I from the house BMS; fall back to channel 225.
    public static func netHousePowerW(voltage: Double?, current: Double?, reportedPowerW: Double?) -> Double? {
        if let voltage = filteredHouseVoltage(voltage), let current = filteredHouseCurrent(current) {
            return voltage * current
        }
        return filteredHousePower(reportedPowerW)
    }

    // MARK: formatting

    public static func formatRPM(_ rpm: Double?) -> String {
        guard let rpm = filteredRPM(rpm) else { return "—" }
        return "\(Int(rpm.rounded())) rpm"
    }

    public static func formatCurrent(_ amps: Double?) -> String {
        guard let amps = filteredHouseCurrent(amps) else { return "—" }
        if amps > currentDeadbandA { return String(format: "+%.1f A", amps) }
        return String(format: "%.1f A", amps)
    }

    /// Whole watts with a charge/discharge sign: "+1,240 W", "-111 W", "0 W".
    /// Values that round to zero are shown as "0 W" (no sign). Missing readings are "—".
    public static func formatPower(_ watts: Double?) -> String {
        guard let watts, watts.isFinite else { return "—" }
        let roundedWatts = watts.rounded()
        guard roundedWatts >= Double(Int.min), roundedWatts <= Double(Int.max) else { return "—" }
        let rounded = Int(roundedWatts)
        if rounded == 0 { return "0 W" }
        let grouped = groupedWholeNumber(abs(rounded))
        return rounded > 0 ? "+\(grouped) W" : "-\(grouped) W"
    }

    /// Thousands separators for whole-watt (and similar) readouts, locale-independent.
    public static func groupedWholeNumber(_ value: Int) -> String {
        let digits = String(abs(value))
        var grouped = ""
        for (index, character) in digits.reversed().enumerated() {
            if index > 0 && index % 3 == 0 { grouped.append(",") }
            grouped.append(character)
        }
        return String(grouped.reversed())
    }

    private static func converted(
        _ state: ChannelState?,
        fallbackType: Int,
        unitScale: Double?,
        now: Date
    ) -> Double? {
        guard let state, let raw = state.rawValue, !state.isEffectivelyUnavailable(now: now) else { return nil }
        if let unitScale { return Double(raw) / unitScale }
        return ValueFormatter.value(raw: raw, type: state.valueType ?? fallbackType)
    }
}
