import AppIntents
import Foundation
import EmpirBusKit

// App Intents for the Shortcuts app, Siri and the Action button. Each run opens its own
// short connection (see RVController). The app does not need to be on screen.

extension RemoteError: @retroactive CustomLocalizedStringResourceConvertible {
    public var localizedStringResource: LocalizedStringResource { LocalizedStringResource(stringLiteral: description) }
}

enum PowerState: String, AppEnum {
    case on, off
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "On/Off"
    static var caseDisplayRepresentations: [PowerState: DisplayRepresentation] = [.on: "On", .off: "Off"]
}

enum BlindsDirection: String, AppEnum {
    case raise, lower
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Blinds Direction"
    static var caseDisplayRepresentations: [BlindsDirection: DisplayRepresentation] = [.raise: "Raise", .lower: "Lower"]
}

enum AwningDirection: String, AppEnum {
    case extend, retract
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Awning Direction"
    static var caseDisplayRepresentations: [AwningDirection: DisplayRepresentation] = [.extend: "Extend", .retract: "Retract"]
}

enum TemperatureScale: String, AppEnum {
    case fahrenheit, celsius
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Temperature Unit"
    static var caseDisplayRepresentations: [TemperatureScale: DisplayRepresentation] = [.fahrenheit: "°F", .celsius: "°C"]
    var unit: TemperatureUnit { self == .fahrenheit ? .fahrenheit : .celsius }
}

// MARK: - Controls

struct SetInteriorLightsIntent: AppIntent {
    static var title: LocalizedStringResource = "Set RV Interior Lights"
    static var description = IntentDescription("Turns all interior lights on or off (All Interior ON / OFF). Returns how many interior lights are on afterwards.")

    @Parameter(title: "Lights", default: .on) var state: PowerState

    static var parameterSummary: some ParameterSummary { Summary("Turn RV interior lights \(\.$state)") }

    func perform() async throws -> some IntentResult & ReturnsValue<Int> & ProvidesDialog {
        guard let profile = RVController.profile else { throw RemoteError.noReading("its channel list (profile missing)") }
        let cmd = try RVController.id(state == .on ? "allInteriorOn" : "allInteriorOff")
        let count: Int = try await RVController.withSession(ids: [cmd] + profile.statusChannelIDs) { session, states in
            try await session.send(RemoteCommands.tap(cmd, family: states[cmd]?.family ?? (state == .on ? .momentary : .toggle)))
            let after = await session.settle(1.5)
            return profile.interiorLightsOn(states: after) ?? 0
        }
        let text = count == 0 ? "RV interior lights are off." : "RV interior lights on: \(count)."
        return .result(value: count, dialog: IntentDialog(stringLiteral: text))
    }
}

struct SetWaterPumpIntent: AppIntent {
    static var title: LocalizedStringResource = "Set RV Water Pump"
    static var description = IntentDescription("Turns the water pump on or off. Returns whether it is on afterwards.")

    @Parameter(title: "Pump", default: .on) var state: PowerState

    static var parameterSummary: some ParameterSummary { Summary("Turn RV water pump \(\.$state)") }

    func perform() async throws -> some IntentResult & ReturnsValue<Bool> & ProvidesDialog {
        let pump = try RVController.id("waterPump")
        let want = state == .on
        let isOn: Bool = try await RVController.withSession(ids: [pump]) { session, states in
            guard states[pump] != nil else { throw RemoteError.noReading("the water pump state") }
            let frames = RemoteCommands.setSwitch(pump, on: want, state: states[pump], family: states[pump]?.family)
            if frames.isEmpty { return want }                 // already in that state
            try await session.send(frames)
            let after = await session.settle(1.0)
            return after[pump]?.on ?? want
        }
        return .result(value: isOn, dialog: IntentDialog(stringLiteral: isOn ? "RV water pump is on." : "RV water pump is off."))
    }
}

struct MoveAllBlindsIntent: AppIntent {
    static var title: LocalizedStringResource = "Raise or Lower All RV Blinds"
    static var description = IntentDescription("Raises or lowers every blind at once (Master Blinds). Running the same direction again while they move stops them, like tapping twice on the Garmin screen.")

    @Parameter(title: "Direction", default: .lower) var direction: BlindsDirection

    static var parameterSummary: some ParameterSummary { Summary("\(\.$direction) all RV blinds") }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let master = RVController.profile?.masterBlinds else { throw RemoteError.noReading("its blinds channels (profile missing)") }
        let ch = direction == .raise ? master.up : master.down
        try await RVController.withSession(ids: [master.up, master.down], statusTimeout: 2) { session, _ in
            // Always a single momentary press, like the app: the controller treats a second
            // press of the same direction while moving as stop.
            try await session.send(RemoteCommands.tap(ch, family: .momentary))
            MotorMemory().record(item: master.up, channel: ch)
        }
        let text = direction == .raise ? "Raising all RV blinds. Run it again to stop." : "Lowering all RV blinds. Run it again to stop."
        return .result(dialog: IntentDialog(stringLiteral: text))
    }
}

struct MoveAwningIntent: AppIntent {
    static var title: LocalizedStringResource = "Extend or Retract RV Awning"
    static var description = IntentDescription("Starts the awning after asking you to confirm (make sure the area is clear). If the awning is already moving, or was started in the last 2 minutes, running it again stops it.")

    @Parameter(title: "Direction", default: .extend) var direction: AwningDirection
    @Parameter(title: "Start Without Asking", description: "Skip the confirmation before the awning starts. Stopping never asks.", default: false)
    var skipConfirmation: Bool

    static var parameterSummary: some ParameterSummary {
        Summary("\(\.$direction) the RV awning") { \.$skipConfirmation }
    }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let extend = try RVController.id("awningExtend"), retract = try RVController.id("awningRetract")
        let tapped = direction == .extend ? extend : retract
        let group = [extend, retract]
        let verb = direction == .extend ? "Extend" : "Retract"
        let memory = MotorMemory()

        // 1) Look first: decide start vs stop from live status + the shared "started recently".
        let action: MotorToggle.Action = try await RVController.withSession(ids: group, statusTimeout: 3) { _, states in
            MotorToggle.action(tapped: tapped, group: group, states: states, lastStarted: memory.recent(item: extend))
        }

        if case .start = action, !skipConfirmation {
            // Confirmation happens with no socket open (the user may take a while).
            let prompt = IntentDialog(stringLiteral: "\(verb) the RV awning? Make sure the area is clear.")
            if #available(iOS 18.0, *) {
                // conditions: [] = always ask. Throws if the user declines, which cancels the intent.
                try await requestConfirmation(conditions: [], actionName: .go, dialog: prompt)
            } else {
                try await requestConfirmation(result: .result(dialog: prompt), confirmationActionName: .go)
            }
        }

        // 2) Act on a fresh connection; re-check in case it changed while confirming.
        let sent: MotorToggle.Action = try await RVController.withSession(ids: group, statusTimeout: 3) { session, states in
            let now = MotorToggle.action(tapped: tapped, group: group, states: states, lastStarted: memory.recent(item: extend))
            // If it started moving while we were asking, this run means "stop" (tap-again);
            // otherwise send what was decided/confirmed.
            var final = action
            if case .start = action, case .stop = now { final = now }
            try await session.send(final.frames(family: .toggle))
            switch final {
            case .start(let ch): memory.record(item: extend, channel: ch)
            case .stop: memory.record(item: extend, channel: nil)
            }
            return final
        }
        let text: String
        switch sent {
        case .start: text = "\(verb == "Extend" ? "Extending" : "Retracting") the RV awning. Run it again to stop."
        case .stop: text = "Stopped the RV awning."
        }
        return .result(dialog: IntentDialog(stringLiteral: text))
    }
}

// MARK: - Status (typed values for If / numeric conditions)

struct GetInteriorTemperatureIntent: AppIntent {
    static var title: LocalizedStringResource = "Get RV Interior Temperature"
    static var description = IntentDescription("Reads the inside temperature (channel 94) as a number, for If conditions such as \"is less than 50\".")

    @Parameter(title: "Unit", default: .fahrenheit) var unit: TemperatureScale

    static var parameterSummary: some ParameterSummary { Summary("Get RV interior temperature in \(\.$unit)") }

    func perform() async throws -> some IntentResult & ReturnsValue<Double> & ProvidesDialog {
        let id = try RVController.id("interiorTemp")
        let c: Double = try await RVController.withSession(ids: [id]) { _, states in
            guard let v = states[id]?.converted(fallbackType: 22) else { throw RemoteError.noReading("the interior temperature") }
            return v
        }
        let t = unit == .fahrenheit ? ValueFormatter.celsiusToFahrenheit(c) : c
        let rounded = (t * 10).rounded() / 10
        return .result(value: rounded, dialog: IntentDialog(stringLiteral: String(format: "It's %.1f %@ inside the RV.", rounded, unit == .fahrenheit ? "°F" : "°C")))
    }
}

struct GetBatteryChargeIntent: AppIntent {
    static var title: LocalizedStringResource = "Get RV Battery Charge"
    static var description = IntentDescription("House battery state of charge, 0–100 %.")

    func perform() async throws -> some IntentResult & ReturnsValue<Double> & ProvidesDialog {
        let s = try await RVController.status()
        guard let soc = s.stateOfCharge else { throw RemoteError.noReading("the battery charge") }
        return .result(value: soc, dialog: IntentDialog(stringLiteral: String(format: "RV battery is at %.0f %%.", soc)))
    }
}

struct GetBatteryVoltageIntent: AppIntent {
    static var title: LocalizedStringResource = "Get RV Battery Voltage"
    static var description = IntentDescription("House battery voltage in volts.")

    func perform() async throws -> some IntentResult & ReturnsValue<Double> & ProvidesDialog {
        let s = try await RVController.status()
        guard let v = s.batteryVoltage else { throw RemoteError.noReading("the battery voltage") }
        let r = (v * 100).rounded() / 100
        return .result(value: r, dialog: IntentDialog(stringLiteral: String(format: "RV battery is at %.2f V.", r)))
    }
}

struct GetTimberlineOnIntent: AppIntent {
    static var title: LocalizedStringResource = "Is RV Timberline On"
    static var description = IntentDescription("True when the Timberline heater reports a mode (Diesel / Electric / Both) or its burner/element is on.")

    func perform() async throws -> some IntentResult & ReturnsValue<Bool> & ProvidesDialog {
        let t = try await RVController.status().timberline
        return .result(value: t != nil, dialog: IntentDialog(stringLiteral: t?.summary ?? "The Timberline is off."))
    }
}

struct GetTimberlineModeIntent: AppIntent {
    static var title: LocalizedStringResource = "Get RV Timberline Mode"
    static var description = IntentDescription("\"Off\", \"Diesel\", \"Electric\" or \"Diesel + Electric\", plus burner state when reported (e.g. \"Diesel · Burner on\").")

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let t = try await RVController.status().timberline
        let text = t.map { [$0.mode ?? "On", $0.activity].compactMap { $0 }.joined(separator: " · ") } ?? "Off"
        return .result(value: text, dialog: IntentDialog(stringLiteral: "Timberline: \(text)"))
    }
}

struct GetInteriorLightsOnIntent: AppIntent {
    static var title: LocalizedStringResource = "Get RV Interior Lights On"
    static var description = IntentDescription("How many interior lights are on (0 = all off).")

    func perform() async throws -> some IntentResult & ReturnsValue<Int> & ProvidesDialog {
        guard let n = try await RVController.status().interiorLightsOn else { throw RemoteError.noReading("the interior lights") }
        return .result(value: n, dialog: IntentDialog(stringLiteral: n == 0 ? "RV interior lights are off." : "RV interior lights on: \(n)."))
    }
}

struct GetWaterPumpIntent: AppIntent {
    static var title: LocalizedStringResource = "Is RV Water Pump On"
    static var description = IntentDescription("True when the water pump is on.")

    func perform() async throws -> some IntentResult & ReturnsValue<Bool> & ProvidesDialog {
        guard let p = try await RVController.status().waterPumpOn else { throw RemoteError.noReading("the water pump state") }
        return .result(value: p, dialog: IntentDialog(stringLiteral: p ? "RV water pump is on." : "RV water pump is off."))
    }
}

struct GetRVStatusIntent: AppIntent {
    static var title: LocalizedStringResource = "Get RV Status"
    static var description = IntentDescription("One line: inside temperature, battery, Timberline, interior lights, water pump. Use it in a notification or message.")

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let text = try await RVController.status().summary(RVController.temperatureUnit)
        return .result(value: text, dialog: IntentDialog(stringLiteral: text))
    }
}

// MARK: - Siri / Spotlight / Action button phrases

struct RVRemoteShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: SetInteriorLightsIntent(), phrases: [
            "Turn \(\.$state) the RV lights in \(.applicationName)",
            "Turn \(\.$state) the lights in \(.applicationName)",
        ], shortTitle: "RV Lights", systemImageName: "lightbulb.fill")
        AppShortcut(intent: MoveAllBlindsIntent(), phrases: [
            "\(\.$direction) the blinds in \(.applicationName)",
            "\(\.$direction) the RV blinds in \(.applicationName)",
        ], shortTitle: "RV Blinds", systemImageName: "blinds.horizontal.closed")
        AppShortcut(intent: MoveAwningIntent(), phrases: [
            "\(\.$direction) the awning in \(.applicationName)",
            "\(\.$direction) the RV awning in \(.applicationName)",
        ], shortTitle: "RV Awning", systemImageName: "sun.haze.fill")
        AppShortcut(intent: SetWaterPumpIntent(), phrases: [
            "Turn \(\.$state) the water pump in \(.applicationName)",
        ], shortTitle: "Water Pump", systemImageName: "drop.circle")
        AppShortcut(intent: GetInteriorTemperatureIntent(), phrases: [
            "What's the RV temperature in \(.applicationName)",
            "What's the temperature in \(.applicationName)",
            "How warm is the RV in \(.applicationName)",
        ], shortTitle: "RV Temperature", systemImageName: "thermometer.medium")
        AppShortcut(intent: GetRVStatusIntent(), phrases: [
            "RV status in \(.applicationName)",
            "How's the RV in \(.applicationName)",
        ], shortTitle: "RV Status", systemImageName: "info.circle")
        AppShortcut(intent: GetBatteryChargeIntent(), phrases: [
            "What's the RV battery in \(.applicationName)",
        ], shortTitle: "RV Battery", systemImageName: "battery.100percent")
    }
}
