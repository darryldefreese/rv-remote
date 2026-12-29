import SwiftUI
import EmpirBusKit

struct ChannelRow: View {
    @Environment(AppModel.self) private var model
    let item: CatalogItem

    var body: some View {
        content
            .disabled(!model.isConnected && item.role != .sensor && item.role != .indicator)
    }

    @ViewBuilder private var content: some View {
        switch item.role {
        case .switch:
            Toggle(isOn: Binding(get: { model.isOn(item.id) }, set: { model.setSwitch(item.id, on: $0) })) {
                RowLabel(item: item)
            }
        case .button:
            Button { model.tap(item.id) } label: { RowLabel(item: item) }
        case .mode:
            Button { model.tap(item.id) } label: {
                HStack {
                    RowLabel(item: item).foregroundStyle(Color.primary)
                    Spacer()
                    if model.isActive(item) {
                        Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(Color.accentColor)
                    }
                }
            }
            .accessibilityAddTraits(model.isActive(item) ? .isSelected : [])
        case .hold:
            if item.pairedButton != nil {
                HoldPairRow(item: item)
            } else {
                HStack {
                    RowLabel(item: item)
                    Spacer()
                    HoldButton(item: item)
                }
            }
        case .motorToggle:
            MotorToggleRow(item: item)
        case .cycle:
            Button { model.tap(item.id) } label: {
                LabeledContent {
                    Text(model.currentOption(item)?.name ?? "—").foregroundStyle(Color.secondary)
                } label: {
                    RowLabel(item: item).foregroundStyle(Color.primary)
                }
            }
            .accessibilityValue(model.currentOption(item)?.name ?? "Unknown")
            .accessibilityHint("Steps to the next setting")
        case .dimmer:
            DimmerRow(item: item)
        case .sensor:
            LabeledContent {
                Text(model.text(item.id)).monospacedDigit()
            } label: {
                RowLabel(item: item)
            }
        case .indicator:
            LabeledContent {
                Image(systemName: model.indicatorOn(item) ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(model.indicatorOn(item) ? Color.green : Color.secondary)
                    .accessibilityLabel(model.indicatorOn(item) ? "On" : "Off")
            } label: {
                RowLabel(item: item)
            }
        case .hidden:
            EmptyView()
        }
    }
}

struct RowLabel: View {
    @Environment(AppModel.self) private var model
    let item: CatalogItem

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let symbol = item.symbol {
                Label(model.displayLabel(item), systemImage: symbol)
            } else {
                Text(model.displayLabel(item))
            }
            if let st = model.states[item.id], st.error {
                Text("Fault")
                    .font(.caption).foregroundStyle(Color.red)
            } else if item.alwaysVisible || item.activeWhenAvailable {
                EmptyView()
            } else if let st = model.states[item.id],
                      item.role == .sensor ? st.isEffectivelyUnavailable() : st.unavailable {
                Text("Unavailable")
                    .font(.caption).foregroundStyle(Color.red)
            }
        }
    }
}

/// One row per motor: name + state, then [Up] [Down] (awning: [Extend] [Retract]). No Stop
/// button: tap a direction to start (the awning asks to confirm; blinds start at once), tap the
/// same direction again while it moves to stop. Runs to the end of travel otherwise.
struct MotorToggleRow: View {
    @Environment(AppModel.self) private var model
    let item: CatalogItem

    var body: some View {
        let running = model.runningDirection(item) ?? model.lastStartedDirection(item)
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(model.displayLabel(item), systemImage: item.symbol ?? "arrow.up.and.down")
                Spacer()
                if let r = running {
                    ProgressView().controlSize(.small)
                    Text("\(model.directionLabel(item, r))…").font(.footnote.weight(.semibold)).foregroundStyle(Color.orange)
                }
            }
            HStack(spacing: 8) {
                direction(item.id, symbol: "chevron.up", running: running)
                if let down = item.pairedButton { direction(down, symbol: "chevron.down", running: running) }
            }
            .controlSize(.regular)
            .labelStyle(.titleAndIcon)
        }
        .padding(.vertical, 4)
    }

    /// While moving (by status, or started from the app), this direction's button shows a stop
    /// icon; tapping it again stops the motor.
    private func direction(_ ch: Int, symbol: String, running: Int?) -> some View {
        let label = model.directionLabel(item, ch)
        let isRunning = running == ch
        return Button { model.motorTap(item, direction: ch) } label: {
            Label(label, systemImage: isRunning ? "stop.fill" : symbol).frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
        .tint(isRunning ? Color.orange : Color.accentColor)
        .accessibilityLabel("\(label) \(model.displayLabel(item))")
        .accessibilityValue(isRunning ? "Moving" : "")
        .accessibilityHint(isRunning ? "Tap again to stop"
                           : (item.family == .momentary ? "Starts the blind; tap again to stop"
                                                        : "Starts after confirmation; tap again to stop"))
    }
}

struct DimmerRow: View {
    @Environment(AppModel.self) private var model
    let item: CatalogItem
    @State private var percent: Double = 0
    @State private var editing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle(isOn: Binding(get: { model.dimmerOn(item) }, set: { model.setDimmerPower(item, on: $0) })) {
                RowLabel(item: item)
            }
            HStack(spacing: 10) {
                Image(systemName: "sun.min").foregroundStyle(Color.secondary)
                Slider(value: $percent, in: 0...100, step: 1, onEditingChanged: { isEditing in
                    editing = isEditing
                    if !isEditing { model.dim(item, percent: percent, final: true) }
                })
                .onChange(of: percent) { _, v in if editing { model.dim(item, percent: v, final: false) } }
                .accessibilityLabel("\(model.displayLabel(item)) brightness")
                Image(systemName: "sun.max.fill").foregroundStyle(Color.secondary)
            }
        }
        .padding(.vertical, 2)
        .onAppear { sync() }
        .onChange(of: model.states[item.id]?.dimLevel) { _, _ in if !editing { sync() } }
    }

    private func sync() {
        if let p = model.dimPercent(item) { percent = p }
    }
}

/// One row per seating motor, same layout as a blind: name, then [Up]/[Out] and [Down]/[In]
/// side by side. Press-and-hold still starts the move; release stops it.
struct HoldPairRow: View {
    @Environment(AppModel.self) private var model
    let item: CatalogItem

    var body: some View {
        let moving = model.isHeld(item) || (item.pairedButton.map { model.isHeld(id: $0) } ?? false)
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(model.displayLabel(item), systemImage: item.symbol ?? "chair.lounge.fill")
                Spacer()
                if moving {
                    ProgressView().controlSize(.small)
                    Text("Moving…").font(.footnote.weight(.semibold)).foregroundStyle(Color.orange)
                }
            }
            HStack(spacing: 8) {
                HoldButton(item: item, channel: item.id, title: directionLabel(0), symbol: directionSymbol(0), paired: true)
                if let pair = item.pairedButton {
                    HoldButton(item: item, channel: pair, title: directionLabel(1), symbol: directionSymbol(1), paired: true)
                }
            }
            .controlSize(.regular)
            .labelStyle(.titleAndIcon)
        }
        .padding(.vertical, 4)
    }

    private func directionLabel(_ index: Int) -> String {
        let labels = item.labels ?? ["Up", "Down"]
        return index < labels.count ? labels[index] : "Direction \(index + 1)"
    }

    private func directionSymbol(_ index: Int) -> String {
        let label = directionLabel(index).lowercased()
        switch label {
        case "up": return "chevron.up"
        case "down": return "chevron.down"
        case "out": return "chevron.right"
        case "in": return "chevron.left"
        default: return index == 0 ? "chevron.up" : "chevron.down"
        }
    }
}

/// Press-and-hold for seating: press on touch-down, release on touch-up.
struct HoldButton: View {
    @Environment(AppModel.self) private var model
    let item: CatalogItem
    var channel: Int? = nil
    var title: String = "Hold"
    var symbol: String? = nil
    var paired = false
    @GestureState private var pressing = false

    private var target: CatalogItem {
        var copy = item
        copy.id = channel ?? item.id
        return copy
    }

    var body: some View {
        let held = model.isHeld(target)
        Group {
            if paired {
                Label(held ? "Moving" : title, systemImage: held ? "circle.fill" : (symbol ?? "hand.tap"))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .background(held ? Color.orange : Color.accentColor.opacity(0.15), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .foregroundStyle(held ? Color.white : Color.accentColor)
            } else {
                Text(held ? "Moving" : "Hold")
                    .font(.callout.weight(.semibold))
                    .padding(.horizontal, 16).padding(.vertical, 8)
                    .background(held ? Color.orange : Color.accentColor.opacity(0.15), in: Capsule())
                    .foregroundStyle(held ? Color.white : Color.accentColor)
            }
        }
        .gesture(DragGesture(minimumDistance: 0).updating($pressing) { _, state, _ in state = true })
        .onChange(of: pressing) { _, isPressing in
            guard model.isConnected else { return }
            if isPressing { model.holdBegan(target) } else { model.holdEnded(target) }
        }
        .sensoryFeedback(.impact(weight: .medium), trigger: held)
        .onDisappear { model.holdEnded(target) }
        .accessibilityLabel(paired ? "Hold to \(title) \(model.displayLabel(item))" : "Hold to \(model.displayLabel(item))")
        .accessibilityHint("Press and hold to move; release to stop")
    }
}
