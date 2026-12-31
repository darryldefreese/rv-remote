import SwiftUI
import EmpirBusKit

/// Top of the Climate tab: the one place the inside temperature and the setpoint appear.
/// Big "Temperature", Timberline status (when on), and a "Setpoint" row with large +/- buttons.
struct ClimateHeader: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Section {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Temperature").font(.subheadline).foregroundStyle(Color.secondary)
                    if let t = model.temperature(model.id("interiorTemp")) {
                        Text(String(format: "%.0f%@", t, model.temperatureSymbol))
                            .font(.system(.largeTitle, design: .rounded, weight: .semibold))
                            .contentTransition(.numericText())
                    } else {
                        Text("—").font(.system(.largeTitle, design: .rounded, weight: .semibold))
                    }
                }
                Spacer()
                if model.isOn(model.id("callForHeat")) {
                    Label("Heating", systemImage: "flame.fill").foregroundStyle(Color.orange)
                } else if model.isOn(model.id("callForCool")) {
                    Label("Cooling", systemImage: "snowflake").foregroundStyle(Color.cyan)
                }
            }
            .padding(.vertical, 4)
            if let tl = model.timberline {
                LabeledContent {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text([tl.mode, tl.activity].compactMap { $0 }.joined(separator: " · "))
                            .foregroundStyle(tl.working ? Color.orange : Color.secondary)
                        if let hint = tl.hint {
                            Text(hint).font(.caption).foregroundStyle(Color.secondary)
                        }
                        if !tl.extras.isEmpty {
                            Text(tl.extras.joined(separator: " · ")).font(.caption).foregroundStyle(Color.secondary)
                        }
                    }
                } label: {
                    Label("Timberline", systemImage: tl.working ? "flame.fill" : "flame")
                }
                .accessibilityElement(children: .combine)
            }
            if model.id("setpoint") != nil, model.id("setpointUp") != nil, model.id("setpointDown") != nil {
                let sp = model.setpointDisplay
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Setpoint").font(.subheadline).foregroundStyle(Color.secondary)
                        Text(sp.text)
                            .font(.system(.title, design: .rounded, weight: .semibold))
                            .monospacedDigit()
                            .opacity(sp.pending ? 0.45 : 1)          // dimmed until the controller confirms
                            .animation(.easeOut(duration: 0.15), value: sp.pending)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Setpoint")
                    .accessibilityValue(sp.pending ? "\(sp.text), waiting for confirmation" : sp.text)
                    Spacer()
                    SetpointButton(symbol: "minus", label: "Lower setpoint") { model.nudgeSetpoint(up: false) }
                    SetpointButton(symbol: "plus", label: "Raise setpoint") { model.nudgeSetpoint(up: true) }
                }
                .padding(.vertical, 6)
                .disabled(!model.isConnected)
                .sensoryFeedback(.impact(weight: .light), trigger: model.setpointTapCount)
            }
        }
    }
}

/// Large (64 pt) round +/- button. Flashes and scales on press and keeps a short highlight after
/// the tap so quick taps are visibly acknowledged.
struct SetpointButton: View {
    let symbol: String
    let label: String
    let action: () -> Void
    @State private var flash = false

    var body: some View {
        Button {
            action()
            flash = true
            Task {
                try? await Task.sleep(nanoseconds: 200_000_000)
                flash = false
            }
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 28, weight: .bold))
                .frame(width: 64, height: 64)
                .background(Circle().fill(Color.accentColor.opacity(flash ? 0.55 : 0.16)))
                .contentShape(Circle())
        }
        .buttonStyle(PressScaleStyle())
        .animation(.easeOut(duration: 0.12), value: flash)
        .accessibilityLabel(label)
    }
}

private struct PressScaleStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.88 : 1)
            .opacity(configuration.isPressed ? 0.8 : 1)
            .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
    }
}
