import SwiftUI
import EmpirBusKit

/// Raise All Blinds · Lower All Blinds (no Stop button), driven by the controller's Master Blinds
/// channels (111 up / 112 down), which move every blind at once. Same rule as one blind:
/// tap to start (immediately, no confirmation), tap the same button again while they move to stop.
struct GroupMotorButtons: View {
    @Environment(AppModel.self) private var model
    let master: CatalogItem

    var body: some View {
        let running = model.runningDirection(master) ?? model.lastStartedDirection(master)
        HStack(spacing: 8) {
            direction(master.id, title: "Raise All Blinds", symbol: "chevron.up.2", running: running)
            if let down = master.pairedButton {
                direction(down, title: "Lower All Blinds", symbol: "chevron.down.2", running: running)
            }
        }
        .buttonStyle(.bordered)
        .labelStyle(.titleAndIcon)
        .lineLimit(1)
        .minimumScaleFactor(0.75)
        .disabled(!model.isConnected)
    }

    private func direction(_ ch: Int, title: String, symbol: String, running: Int?) -> some View {
        let isRunning = running == ch
        return Button { model.motorTap(master, direction: ch) } label: {
            Label(title, systemImage: isRunning ? "stop.fill" : symbol).frame(maxWidth: .infinity)
        }
        .tint(isRunning ? Color.orange : Color.accentColor)
        .accessibilityValue(isRunning ? "Moving" : "")
        .accessibilityHint(isRunning ? "Tap again to stop all blinds" : "Starts all blinds; tap again to stop")
    }
}
