import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

@main
struct RVRemoteApp: App {
    @State private var model = AppModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                #if targetEnvironment(macCatalyst)
                .onAppear { Self.configureCatalystWindow() }
                #endif
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                model.becameActive()
                #if targetEnvironment(macCatalyst)
                Self.configureCatalystWindow()
                #endif
            case .background: model.enteredBackground()   // releases holds, closes socket
            default: break
            }
        }
        #if targetEnvironment(macCatalyst)
        .defaultSize(width: 430, height: 800)
        #endif
    }

    #if targetEnvironment(macCatalyst)
    /// Phone-like default window; don't let it shrink smaller than a usable compact layout.
    private static func configureCatalystWindow() {
        let minimum = CGSize(width: 390, height: 640)
        for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
            scene.sizeRestrictions?.minimumSize = minimum
        }
    }
    #endif
}
