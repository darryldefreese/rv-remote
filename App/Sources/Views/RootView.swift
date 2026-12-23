import SwiftUI
import EmpirBusKit

/// Tab bar: Home dashboard, then one tab per profile tab (Lights, Climate, Systems), then More.
struct RootView: View {
    @Environment(AppModel.self) private var model
    @State private var selection = "home"

    var body: some View {
        TabView(selection: $selection) {
            HomeView(selection: $selection)
                .tabItem { Label("Home", systemImage: "house.fill") }
                .tag("home")
            ForEach(model.tabs.filter { $0.id != "more" }) { tab in
                ControlsTabView(tab: tab)
                    .tabItem { Label(tab.title, systemImage: tab.symbol) }
                    .tag(tab.id)
            }
            MoreView()
                .tabItem { Label("More", systemImage: "ellipsis.circle") }
                .tag("more")
        }
        .sensoryFeedback(.impact(flexibility: .soft), trigger: model.commandCount)
        .sensoryFeedback(.error, trigger: model.commandErrorCount)
        .confirmationDialog(
            pendingTitle,
            isPresented: Binding(get: { model.pendingMotorStart != nil },
                                 set: { if !$0 { model.pendingMotorStart = nil } }),
            titleVisibility: .visible
        ) {
            Button(model.pendingMotorStart.map { model.motorActionTitle($0.item, $0.action) } ?? "Start") { model.confirmMotorStart() }
            Button("Cancel", role: .cancel) { model.pendingMotorStart = nil }
        } message: {
            Text("Make sure the area is clear. Tap the same button again to stop. Otherwise it runs to the end of travel.")  // awning only; blinds start without asking
        }
    }

    private var pendingTitle: String {
        guard let p = model.pendingMotorStart else { return "" }
        return "\(model.motorActionTitle(p.item, p.action))?"
    }
}

struct ControlsTabView: View {
    let tab: CatalogTab

    var body: some View {
        NavigationStack {
            SectionsList(sections: tab.sections, showsClimateHeader: tab.id == "climate",
                         showsSolarCard: tab.id == "systems")
                .navigationTitle(tab.title)
        }
    }
}

/// Native inset-grouped list of profile sections.
struct SectionsList: View {
    @Environment(AppModel.self) private var model
    let sections: [CatalogSection]
    var showsClimateHeader = false
    var showsSolarCard = false

    var body: some View {
        List {
            if showsClimateHeader { ClimateHeader() }
            // Garmin-only Secondary Alternator card (Systems tab). Uses EmpirBus RPM and
            // house-battery channels, so it stays up when the Pi / Rover API is offline.
            if showsSolarCard {
                Section {
                    AlternatorCard()
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                }
            }
            // Optional read-only Solar / Rover card (Systems tab only). Renders nothing when
            // no Solar / Rover API URL is configured; shows a calm offline state if the Pi is down.
            if showsSolarCard, case .unconfigured = model.roverState {
            } else if showsSolarCard {
                Section {
                    RoverSolarCard()
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                }
            }
            ForEach(sections) { section in
                let items = model.visibleItems(section)
                // e.g. Solar with only the "Charging" lamp and no readings: hide the whole card.
                if !section.isHidden(visibleIDs: items.map(\.id)) {
                    Section {
                        if section.allButtons, let master = model.groupMaster(section) {
                            GroupMotorButtons(master: master).padding(.vertical, 4)
                        }
                        ForEach(section.allButtons ? model.rowItems(section) : items) { item in ChannelRow(item: item) }
                    } header: {
                        Label(section.name, systemImage: section.symbol ?? "square.grid.2x2")
                    } footer: {
                        if let footer = section.footer { Text(footer) }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .refreshable { await model.reconnect() }
        .overlay {
            if sections.isEmpty {
                OfflineView()
            }
        }
        .statusBanner()
    }
}

struct OfflineView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ContentUnavailableView {
            Label("Not Connected", systemImage: "antenna.radiowaves.left.and.right.slash")
        } description: {
            Text(model.configNote.isEmpty ? "Connecting to \(model.host)…" : model.configNote)
        } actions: {
            Button("Try Again") { model.becameActive() }
                .buttonStyle(.borderedProminent)
        }
    }
}
