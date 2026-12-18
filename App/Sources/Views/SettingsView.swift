import SwiftUI
import EmpirBusKit

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var hostDraft = ""

    var body: some View {
        @Bindable var model = model
        Form {
            Section {
                TextField("IP:port", text: $hostDraft)
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                Button("Save & Reconnect") {
                    model.host = hostDraft.trimmingCharacters(in: .whitespaces)
                    model.reconnectWithNewHost()
                }
                .disabled(hostDraft.isEmpty || hostDraft == model.host)
                Button("Re-download Channel List") { model.clearConfigCache() }
            } header: {
                Text("Controller")
            } footer: {
                Text("Turn on Tailscale to reach the RV from anywhere.")
            }
            Section("Display") {
                Picker("Temperature", selection: $model.temperatureUnit) {
                    Text("°F").tag(TemperatureUnit.fahrenheit)
                    Text("°C").tag(TemperatureUnit.celsius)
                }
                .pickerStyle(.segmented)
                Toggle("Hide Uninstalled Options", isOn: $model.hideUninstalled)
            }
            Section("Data Used This Session") {
                LabeledContent("Layout download", value: ByteCountFormatter.string(fromByteCount: Int64(model.configBytes), countStyle: .file))
                LabeledContent("Live data in", value: ByteCountFormatter.string(fromByteCount: Int64(model.bytesIn), countStyle: .file))
                LabeledContent("Sent", value: ByteCountFormatter.string(fromByteCount: Int64(model.bytesOut), countStyle: .file))
            }
            Section("Diagnostics") {
                Toggle("Log Raw Frames", isOn: $model.debugLog)
                if model.debugLog {
                    NavigationLink("Frame Log (\(model.frameLog.count))") {
                        List(Array(model.frameLog.reversed().enumerated()), id: \.offset) { entry in
                            Text(entry.element).font(.caption2.monospaced())
                        }
                        .toolbar { ShareLink(item: model.frameLog.joined(separator: "\n")) }
                        .navigationTitle("Frame Log")
                    }
                }
                if let profile = model.profileName {
                    LabeledContent("Coach profile", value: profile)
                }
            }
        }
        .navigationTitle("Settings")
        .onAppear { hostDraft = model.host }
    }
}
