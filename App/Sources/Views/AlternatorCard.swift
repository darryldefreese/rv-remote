import SwiftUI
import EmpirBusKit

/// Garmin-only Secondary Alternator card for the Systems tab.
/// Uses EmpirBus Engine RPM (104) and house-battery voltage/current/power.
/// Independent of the Raspberry Pi / Rover API: still shown when that URL is blank or the Pi is offline.
struct AlternatorCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let snap = model.alternator
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 8) {
                Label("Secondary Alternator", systemImage: "engine.combustion.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(tint(for: snap.state))
                statusPill(text: snap.statusLabel, color: tint(for: snap.state))
                Spacer()
            }

            HStack(alignment: .top, spacing: 8) {
                metricColumn(title: "Engine", primary: snap.rpmText, secondary: engineCaption(snap))
                if snap.engineRunning {
                    metricColumn(
                        title: snap.flowLabel,
                        primary: snap.powerText,
                        secondary: snap.currentText
                    )
                    metricColumn(
                        title: "House",
                        primary: voltageText(snap.houseVoltage),
                        secondary: shoreCaption(snap)
                    )
                } else {
                    metricColumn(
                        title: "House",
                        primary: voltageText(snap.houseVoltage),
                        secondary: houseCurrentAndPower(snap)
                    )
                }
            }

            if let caption = snap.detailCaption {
                Text(caption)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(
            Color(.secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 18, style: .continuous)
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText(snap))
    }

    private func metricColumn(title: String, primary: String, secondary: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(primary)
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Text(secondary)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func statusPill(text: String, color: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.16), in: Capsule())
            .foregroundStyle(color)
    }

    private func tint(for state: AlternatorRunState) -> Color {
        switch state {
        case .charging: return .green
        case .running: return .blue
        case .engineOff, .standby: return .secondary
        }
    }

    private func engineCaption(_ snap: AlternatorSnapshot) -> String {
        switch snap.state {
        case .charging, .running: return "Running"
        case .engineOff: return "Off"
        case .standby: return "No RPM reading"
        }
    }

    private func voltageText(_ volts: Double?) -> String {
        guard let volts else { return "—" }
        return String(format: "%.1f V", volts)
    }

    /// Engine-off House column: current and net watts on one line, e.g. "-2.1 A · -111 W".
    private func houseCurrentAndPower(_ snap: AlternatorSnapshot) -> String {
        let current = snap.currentText
        let power = snap.powerText
        if current == "—" { return power }
        if power == "—" { return current }
        return "\(current) · \(power)"
    }

    private func shoreCaption(_ snap: AlternatorSnapshot) -> String {
        snap.shorePresent ? "Shore connected" : "Off shore"
    }

    private func accessibilityText(_ snap: AlternatorSnapshot) -> String {
        var parts = ["Secondary Alternator", snap.statusLabel, snap.rpmText]
        if snap.engineRunning {
            parts.append(snap.flowLabel)
            parts.append(snap.powerText)
            parts.append(snap.currentText)
        }
        parts.append("House")
        parts.append(voltageText(snap.houseVoltage))
        if !snap.engineRunning {
            parts.append(houseCurrentAndPower(snap))
        }
        return parts.joined(separator: ", ")
    }
}
