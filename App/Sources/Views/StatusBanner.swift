import SwiftUI
import EmpirBusKit

/// Subtle floating capsule shown only when not live. Tap it to force an immediate reconnect.
struct StatusBanner: ViewModifier {
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        content.safeAreaInset(edge: .bottom) {
            if !model.isConnected {
                Button { model.forceReconnect() } label: {
                    HStack(spacing: 8) {
                        switch model.connection {
                        case .connecting:
                            ProgressView().controlSize(.small)
                            Text("Connecting…")
                        default:
                            Image(systemName: "wifi.exclamationmark")
                            if let t = model.lastStatusAt {
                                Text("Offline · values from \(Text(t, style: .relative)) ago")
                            } else {
                                Text("Offline")
                            }
                        }
                    }
                    .font(.footnote)
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(.regularMaterial, in: Capsule())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.primary)
                .padding(.bottom, 6)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.default, value: model.isConnected)
    }
}

extension View {
    func statusBanner() -> some View { modifier(StatusBanner()) }
}
