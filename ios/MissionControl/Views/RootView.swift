import SwiftUI

/// The app shell: Board and Settings tabs, the active environment's
/// name persistently in the Board header, and a DEMO DATA banner on
/// every screen while the Demo source is active (absent in live mode).
struct RootView: View {
    @EnvironmentObject private var state: AppState

    var body: some View {
        VStack(spacing: 0) {
            if state.source == .demo {
                Text("DEMO DATA — simulated environment")
                    .font(.caption.bold())
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .background(Color.orange)
                    .foregroundStyle(Color.black)
            }
            TabView {
                BoardView()
                    .tabItem {
                        Label("Board", systemImage: "rectangle.grid.1x2")
                    }
                SettingsView()
                    .tabItem {
                        Label("Settings", systemImage: "gearshape")
                    }
            }
        }
    }
}
