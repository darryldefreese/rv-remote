import SwiftUI
import EmpirBusKit

/// Glanceable dashboard: climate, battery, tanks, power, quick actions.
struct HomeView: View {
    @Environment(AppModel.self) private var model
    @Binding var selection: String

    private let columns = [GridItem(.adaptive(minimum: 160), spacing: 12)]

    var body: some View {
        NavigationStack {
            ScrollView {
                if model.tabs.isEmpty && model.states.isEmpty {
                    OfflineView().padding(.top, 80)
                } else {
                    VStack(alignment: .leading, spacing: 16) {
                        ConnectionSummary()
                        LazyVGrid(columns: columns, spacing: 12) {
                            ClimateCard().onTapGesture { selection = "climate" }
                            BatteryCard().onTapGesture { selection = "systems" }
                            TanksCard().onTapGesture { selection = "systems" }
                            PowerCard().onTapGesture { selection = "systems" }
                        }
                        QuickActionsCard()
                        SeatingCard()
                    }
                    .padding()
                }
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle(model.profileName ?? "My RV")
            .refreshable { await model.reconnect() }
            .statusBanner()
        }
    }
}

struct Card<Content: View>: View {
    let title: String
    let symbol: String
    var tint: Color = .accentColor
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: symbol)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(tint)
            content
        }
        .frame(maxWidth: .infinity, minHeight: 120, alignment: .topLeading)
        .padding()
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .contentShape(Rectangle())
    }
}

struct ConnectionSummary: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(model.isConnected ? Color.green : Color.orange).frame(width: 8, height: 8)
            Text(model.isConnected ? "Live" : "Offline")
                .fontWeight(.semibold)
            if let t = model.lastStatusAt {
                Text("· Updated \(Text(t, style: .relative)) ago")
            }
            Spacer()
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .combine)
    }
}

struct ClimateCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Card(title: "Inside", symbol: "thermometer.medium", tint: .orange) {
            if let t = model.temperature(model.id("interiorTemp")) {
                Text("\(Int(t.rounded()))°")
                    .font(.system(.largeTitle, design: .rounded, weight: .semibold))
                    .contentTransition(.numericText())
            } else {
                Text("—").font(.system(.largeTitle, design: .rounded, weight: .semibold))
            }
            if model.isOn(model.id("callForHeat")) {
                Label("Heating", systemImage: "flame.fill").font(.caption).foregroundStyle(.orange)
            } else if model.isOn(model.id("callForCool")) {
                Label("Cooling", systemImage: "snowflake").font(.caption).foregroundStyle(.cyan)
            } else if let sp = model.id("setpoint"), model.states[sp] != nil {
                Text("Setpoint \(model.text(sp))").font(.caption).foregroundStyle(.secondary)
            }
            if let tl = model.timberline {
                Label(tl.summary, systemImage: tl.working ? "flame.fill" : "flame")
                    .font(.caption)
                    .foregroundStyle(tl.working ? Color.orange : Color.secondary)
                    .lineLimit(3)
                    .accessibilityLabel(tl.summary + (tl.extras.isEmpty ? "" : ", " + tl.extras.joined(separator: ", ")))
            }
        }
    }
}

struct BatteryCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Card(title: "Battery", symbol: "battery.100percent", tint: .green) {
            HStack(alignment: .center, spacing: 14) {
                let soc = model.number(model.id("soc"))
                Gauge(value: min(max(soc ?? 0, 0), 100), in: 0...100) {
                    Text("SOC")
                } currentValueLabel: {
                    Text(soc.map { "\(Int($0.rounded()))" } ?? "—")
                }
                .gaugeStyle(.accessoryCircularCapacity)
                .tint(socColor(soc))
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.text(model.id("batteryVoltage"))).font(.headline).monospacedDigit()
                    Text(model.text(model.id("batteryCurrent"))).font(.subheadline).monospacedDigit()
                        .foregroundStyle(.secondary)
                    Text(model.alternator.powerText)
                        .font(.subheadline)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
            }
            // Label on its own line, the value on one line underneath (same as the Power card's Shore row).
            VStack(alignment: .leading, spacing: 2) {
                Text("Time remaining")
                    .font(.caption)
                Text(model.text(model.id("timeRemaining")))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
        }
    }

    private func socColor(_ soc: Double?) -> Color {
        guard let soc else { return .gray }
        return soc < 20 ? .red : soc < 40 ? .orange : .green
    }
}

struct TanksCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Card(title: "Tanks", symbol: "drop.fill", tint: .blue) {
            VStack(spacing: 8) {
                tank("Fresh", key: "fresh", tint: .blue)
                tank("Grey", key: "grey", tint: .gray)
                tank("Black", key: "black", tint: .brown)
            }
        }
    }

    private func tank(_ name: String, key: String, tint: Color) -> some View {
        let v = model.number(model.id(key))
        return Gauge(value: min(max(v ?? 0, 0), 100), in: 0...100) {
            Text(name)
        } currentValueLabel: {
            Text(v.map { "\(Int($0.rounded()))%" } ?? "—")
        }
        .gaugeStyle(.accessoryLinearCapacity)
        .tint(tint)
        .font(.caption)
    }
}

struct PowerCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let shoreID = model.id("shoreVoltage")
        let shoreState = shoreID.flatMap { model.states[$0] }
        let atsUnavailable = shoreState?.unavailable == true
        let voltage = atsUnavailable ? nil : model.number(shoreID)
        let acInput = model.number(ShorePowerDisplay.acInputVoltageChannel)
        let status = ShorePowerDisplay.status(convertedVoltage: voltage,
                                              raw: shoreState?.rawValue,
                                              valueType: shoreState?.valueType,
                                              atsUnavailable: atsUnavailable,
                                              acInputVoltage: acInput,
                                              shoreFlagOn: model.shoreFlagOn)
        Card(title: "Power", symbol: "bolt.fill", tint: .yellow) {
            // Label on its own line, the full value on one line underneath (never wraps next to the label).
            VStack(alignment: .leading, spacing: 2) {
                Label("Shore", systemImage: status == .disconnected ? "battery.100percent" : "powerplug.fill")
                Text(ShorePowerDisplay.line(voltage: voltage,
                                            limitAmps: model.number(model.id("shoreLimit")),
                                            raw: shoreState?.rawValue,
                                            valueType: shoreState?.valueType,
                                            atsUnavailable: atsUnavailable,
                                            acInputVoltage: acInput,
                                            shoreFlagOn: model.shoreFlagOn))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                if status == .disconnected {
                    Label("On battery", systemImage: "battery.100percent")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    // House-bank net watts from EmpirBus V × I (channel 225 fallback).
                    // Independent of the optional Pi solar readout below.
                    if model.alternator.housePowerW != nil {
                        Text(model.alternator.powerText)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }
                }
            }
            if model.isOn(model.id("inverting")) {
                Label("Inverter on", systemImage: "arrow.triangle.2.circlepath").font(.caption).foregroundStyle(.secondary)
            } else if model.shorePresent, model.isOn(model.id("passthrough")) {
                Label("AC passthrough", systemImage: "arrow.right").font(.caption).foregroundStyle(.secondary)
            }
            // Optional Pi solar readout. Hidden when there is no Rover reading so a down
            // Pi never blanks Shore or the rest of Home.
            if let solar = RoverSolarPresentation.homeReading(from: model.roverState) {
                HomeSolarSection(reading: solar)
            }
        }
        .font(.subheadline)
    }
}

/// Compact Home Power solar block: sun + Solar + mode pill, then PV watts and V/A.
struct HomeSolarSection: View {
    let reading: RoverHomeSolarReading

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Label("Solar", systemImage: "sun.max.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.orange)
                Text(reading.badge.label)
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(badgeColor.opacity(0.16), in: Capsule())
                    .foregroundStyle(badgeColor)
            }
            Text("PV")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .padding(.top, 4)
            Text(reading.wattsText)
                .font(.title2.weight(.bold))
                .monospacedDigit()
            Text(reading.detailText)
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Solar \(reading.badge.label), PV \(reading.wattsText), \(reading.detailText)")
    }

    private var badgeColor: Color {
        switch reading.badge.tone {
        case .green: return .green
        case .blue: return .blue
        case .orange: return .orange
        case .secondary: return .secondary
        }
    }
}

struct QuickActionsCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Card(title: "Quick Actions", symbol: "bolt.circle", tint: .accentColor) {
            if let pump = model.id("waterPump") {
                Toggle(isOn: Binding(get: { model.isOn(pump) }, set: { model.setSwitch(pump, on: $0) })) {
                    Label("Water Pump", systemImage: "drop.circle")
                }
            }
            if model.id("allInteriorOn") != nil || model.id("allInteriorOff") != nil {
                InteriorLightsToggle()
            }
            Divider()
            // Raise / Lower All Blinds (Master 111/112): tap to start, tap again to stop
            if let blinds = model.allButtonsSection, let master = model.groupMaster(blinds) {
                GroupMotorButtons(master: master)
                    .controlSize(.large)
            }
            AwningQuickButton()
                .controlSize(.large)
        }
        .disabled(!model.isConnected)
    }
}

/// One button: "Awning" when idle (asks Extend/Retract and confirms). While moving (or just
/// started) it becomes that direction, e.g. "Extending", and tapping it again stops it, the
/// same as tapping Extend again. No separate Stop button.
struct AwningQuickButton: View {
    @Environment(AppModel.self) private var model
    @State private var choosing = false

    var body: some View {
        if let id = model.id("awningExtend"), let awning = model.motorItem(containing: id),
           let dir = model.runningDirection(awning) ?? model.lastStartedDirection(awning) {
            let label = model.directionLabel(awning, dir)
            Button {
                model.motorTap(awning, direction: dir)       // tap again = stop
            } label: {
                Label(label == "Extend" ? "Extending" : label == "Retract" ? "Retracting" : label,
                      systemImage: "stop.fill").frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .tint(Color.orange)
            .accessibilityLabel("Awning \(label == "Extend" ? "extending" : "retracting")")
            .accessibilityHint("Tap again to stop")
        } else {
            Button { choosing = true } label: {
                Label("Awning", systemImage: "sun.haze").frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .confirmationDialog("Awning", isPresented: $choosing) {
                Button("Extend Awning") { if let id = model.id("awningExtend") { model.motorTap(id: id); model.confirmMotorStart() } }
                Button("Retract Awning") { if let id = model.id("awningRetract") { model.motorTap(id: id); model.confirmMotorStart() } }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Make sure the area is clear. Tap the button again to stop; it also stops by itself at the end of travel.")
            }
        }
    }
}

/// Shows whether any interior light is really on (from the lights' own status; channels
/// 1/2 never report on) and sends All Interior ON (1) or All Interior OFF (2).
struct InteriorLightsToggle: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let count = model.interiorLightsOnCount
        Toggle(isOn: Binding(get: { count > 0 }, set: { model.setAllInteriorLights(on: $0) })) {
            Label {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Interior Lights")
                    Text(count == 0 ? "All off" : "\(count) on")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } icon: {
                Image(systemName: count > 0 ? "lightbulb.fill" : "lightbulb")
            }
        }
        .accessibilityValue(count == 0 ? "All off" : "\(count) on")
    }
}

/// Front-page Seating card (press-and-hold sofa & ottoman motors), reusing the same
/// paired row layout and holdBegan/holdEnded behavior as the Seating section under More.
struct SeatingCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let section = model.seatingSection {
            let items = model.visibleItems(section).filter { $0.role == .hold }
            if !items.isEmpty {
                Card(title: section.name, symbol: section.symbol ?? "chair.lounge.fill", tint: .accentColor) {
                    VStack(spacing: 10) {
                        ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                            if index > 0 { Divider() }
                            if item.pairedButton != nil {
                                HoldPairRow(item: item)
                            } else {
                                HStack {
                                    RowLabel(item: item)
                                    Spacer()
                                    HoldButton(item: item)
                                }
                            }
                        }
                    }
                    Text(section.footer ?? "Press and hold to move.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.top, 2)
                }
                .disabled(!model.isConnected)
            }
        }
    }
}
