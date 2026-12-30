import SwiftUI
import EmpirBusKit

/// Optional read-only Solar / Rover Boost dashboard card with 24-hour sparkline.
/// Completely independent of EmpirBus: hidden when unconfigured, calm offline state if Pi is unreachable.
struct RoverSolarCard: View {
    @Environment(AppModel.self) private var model
    @State private var metric: RoverSparklineMetric = .solarWatts
    @State private var confirmingPiShutdown = false

    var body: some View {
        switch model.roverState {
        case .unconfigured:
            EmptyView()
        case .loading(let lastKnown, let history):
            if let latest = lastKnown {
                loadedCard(latest: latest, history: history, isOffline: false, statusNote: nil)
            } else {
                compactStatusCard(
                    badgeText: "Connecting",
                    badgeColor: .secondary,
                    message: "Connecting to solar monitor…",
                    showSpinner: true
                )
            }
        case .loaded(let latest, let history, _):
            loadedCard(latest: latest, history: history, isOffline: false, statusNote: nil)
        case .offline(let lastKnown, let history, let message):
            if let latest = lastKnown {
                loadedCard(latest: latest, history: history, isOffline: true, statusNote: message)
            } else {
                compactStatusCard(
                    badgeText: "Offline",
                    badgeColor: .orange,
                    message: message,
                    showSpinner: false
                )
            }
        }
    }

    private func compactStatusCard(
        badgeText: String,
        badgeColor: Color,
        message: String,
        showSpinner: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Label("Solar", systemImage: "sun.max.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.orange)
                statusPill(text: badgeText, color: badgeColor)
                Spacer()
                if showSpinner {
                    ProgressView().controlSize(.small)
                } else {
                    Button {
                        Task { await model.refreshRover() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.footnote.weight(.semibold))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Retry solar monitor")
                }
            }
            Text(message)
                .font(.footnote)
                .foregroundStyle(.secondary)
            piShutdownControl(enabled: false)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(
            Color(.secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 18, style: .continuous)
        )
    }

    private func loadedCard(
        latest: RoverLatest,
        history: [RoverHistoryPoint],
        isOffline: Bool,
        statusNote: String?
    ) -> some View {
        let isStale = latest.isStale()
        let badge = RoverSolarPresentation.badge(latest: latest, isOffline: isOffline, isStale: isStale)
        let series = RoverSparklineSeries.build(from: history, metric: metric)

        return VStack(alignment: .leading, spacing: 12) {
            // Header: title + state pill + relative age
            HStack(alignment: .center, spacing: 8) {
                Label("Solar", systemImage: "sun.max.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.orange)
                statusPill(text: badge.label, color: roverBadgeColor(badge.tone))
                Spacer()
                Text(isOffline ? "Last seen \(latest.ageDescription())" : "Updated \(latest.ageDescription())")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }

            if let statusNote, isOffline {
                Text("\(statusNote) · Showing last reading")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            // Key metrics row
            HStack(alignment: .top, spacing: 8) {
                metricColumn(
                    title: "PV",
                    primary: RoverSolarPresentation.wattsText(pvW: latest.pvW),
                    secondary: RoverSolarPresentation.detailText(pvV: latest.pvV, pvA: latest.pvA)
                )
                metricColumn(
                    title: "Battery",
                    primary: String(format: "%.1f V", latest.batteryV),
                    secondary: String(format: "%.1f A", latest.chargeA)
                )
                metricColumn(
                    title: "Today",
                    primary: "\(latest.todayWh) Wh",
                    secondary: "\(latest.todayAh) Ah · \(latest.todayMaxW)W pk"
                )
                metricColumn(
                    title: "Ctrl",
                    primary: controllerTempText(latest),
                    secondary: latest.faultsHex == "00000000" ? "No faults" : "Fault \(latest.faultsHex)"
                )
            }

            // 24-hour sparkline
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text("24h Trend")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    if !series.points.isEmpty {
                        Text(rangeText(series: series, metric: metric))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    Spacer()
                    Picker("Sparkline metric", selection: $metric) {
                        ForEach(RoverSparklineMetric.allCases) { option in
                            Text(option.shortLabel).tag(option)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 170)
                    .controlSize(.mini)
                }

                if series.points.count >= 2 {
                    RoverSparklineView(
                        series: series,
                        tint: metric == .solarWatts ? .orange : .green
                    )
                    .frame(height: 52)
                    .accessibilityLabel("24 hour \(metric.shortLabel) trend, \(rangeText(series: series, metric: metric))")
                } else {
                    Text("Collecting 24-hour history…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
                }
            }

            piShutdownControl(enabled: !isOffline)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(
            Color(.secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 18, style: .continuous)
        )
    }

    /// "Shut down Pi": asks the Pi logger to power off cleanly before the RV is turned off.
    /// Disabled while the Pi is offline, while sending, while shutting down, and after it is off.
    @ViewBuilder
    private func piShutdownControl(enabled: Bool) -> some View {
        let state = model.piShutdownState
        let busy = state == .sending || state == .shuttingDown || state == .poweredOff
        VStack(alignment: .leading, spacing: 6) {
            Divider()
            HStack(spacing: 10) {
                Button(role: .destructive) {
                    confirmingPiShutdown = true
                } label: {
                    Label(state == .sending ? "Sending…" : "Shut down Pi", systemImage: "power")
                        .font(.footnote.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(!enabled || busy)
                .accessibilityHint("Asks the Pi logger to shut down cleanly before the RV is turned off")
                Spacer()
                piShutdownStatus(state: state, enabled: enabled)
            }
        }
        .alert("Shut down the Pi logger?", isPresented: $confirmingPiShutdown) {
            Button("Cancel", role: .cancel) {}
            Button("Shut Down", role: .destructive) {
                Task { await model.shutDownPi() }
            }
        } message: {
            Text("Do this right before turning the RV off. It will start again the next time power comes on.")
        }
    }

    @ViewBuilder
    private func piShutdownStatus(state: PiShutdownState, enabled: Bool) -> some View {
        switch state {
        case .shuttingDown:
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.mini)
                Text(PiShutdownPresentation.statusLabel(for: state) ?? "Shutting down Pi…")
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .accessibilityElement(children: .combine)
        case .poweredOff:
            Label(PiShutdownPresentation.statusLabel(for: state) ?? "Safe to unplug", systemImage: "checkmark.circle.fill")
                .font(.caption)
                .foregroundStyle(.green)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .accessibilityLabel(PiShutdownPresentation.accessibilityLabel(for: state) ?? "Pi is off, safe to unplug")
        case .failed(let message):
            Text(message)
                .font(.caption)
                .foregroundStyle(.orange)
                .multilineTextAlignment(.trailing)
        case .idle, .sending:
            if !enabled {
                Text("Pi offline")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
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

    private func controllerTempText(_ latest: RoverLatest) -> String {
        switch model.temperatureUnit {
        case .fahrenheit:
            return "\(latest.controllerTempFahrenheit)°F"
        case .celsius:
            return "\(latest.controllerTempC)°C"
        }
    }

    private func rangeText(series: RoverSparklineSeries, metric: RoverSparklineMetric) -> String {
        switch metric {
        case .solarWatts:
            return "\(Int(series.minValue.rounded()))–\(Int(series.maxValue.rounded())) W"
        case .batteryVoltage:
            return String(format: "%.1f–%.1f V", series.minValue, series.maxValue)
        }
    }
}

private func roverBadgeColor(_ tone: RoverSolarBadgeTone) -> Color {
    switch tone {
    case .green: return .green
    case .blue: return .blue
    case .orange: return .orange
    case .secondary: return .secondary
    }
}

/// Zero-dependency SwiftUI Canvas sparkline with subtle gradient fill and endpoint dot.
private struct RoverSparklineView: View {
    let series: RoverSparklineSeries
    let tint: Color

    var body: some View {
        Canvas { context, size in
            let points = series.points
            guard points.count >= 2, size.width > 4, size.height > 4 else { return }

            let insetX: CGFloat = 3
            let insetY: CGFloat = 5
            let plotW = size.width - insetX * 2
            let plotH = size.height - insetY * 2

            let coords: [CGPoint] = points.map { pt in
                CGPoint(
                    x: insetX + CGFloat(pt.x) * plotW,
                    y: insetY + CGFloat(1.0 - pt.y) * plotH
                )
            }

            // Subtle baseline
            var base = Path()
            base.move(to: CGPoint(x: insetX, y: size.height - insetY))
            base.addLine(to: CGPoint(x: size.width - insetX, y: size.height - insetY))
            context.stroke(base, with: .color(.secondary.opacity(0.18)), lineWidth: 1)

            // Line path
            var line = Path()
            line.move(to: coords[0])
            for pt in coords.dropFirst() {
                line.addLine(to: pt)
            }

            // Fill path underneath
            var fill = line
            fill.addLine(to: CGPoint(x: coords[coords.count - 1].x, y: size.height - insetY))
            fill.addLine(to: CGPoint(x: coords[0].x, y: size.height - insetY))
            fill.closeSubpath()

            context.fill(
                fill,
                with: .linearGradient(
                    Gradient(colors: [tint.opacity(0.28), tint.opacity(0.02)]),
                    startPoint: CGPoint(x: 0, y: insetY),
                    endPoint: CGPoint(x: 0, y: size.height - insetY)
                )
            )
            context.stroke(
                line,
                with: .color(tint),
                style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round)
            )

            // Endpoint dot
            if let last = coords.last {
                let dotRect = CGRect(x: last.x - 3, y: last.y - 3, width: 6, height: 6)
                context.fill(Path(ellipseIn: dotRect), with: .color(tint))
            }
        }
    }
}
