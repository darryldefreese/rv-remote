import SwiftUI
import EmpirBusKit

struct MoreView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        NavigationStack {
            List {
                if let more = model.tab("more") {
                    Section {
                        ForEach(more.sections) { section in
                            NavigationLink {
                                SectionsList(sections: [section]).navigationTitle(section.name)
                            } label: {
                                HStack {
                                    Label(section.name, systemImage: section.symbol ?? "square.grid.2x2")
                                    Spacer()
                                    if section.items.contains(where: { $0.role == .motorToggle && model.motorBusy($0) }) {
                                        Text("Moving").font(.footnote).foregroundStyle(Color.orange)
                                    }
                                }
                            }
                        }
                    }
                }
                Section {
                    NavigationLink { SettingsView() } label: { Label("Settings", systemImage: "gearshape") }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("More")
            .statusBanner()
        }
    }
}
