import SwiftUI

/// The app shell keeps the active source visible above every destination.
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
            } else {
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text(state.activeEnvironmentName)
                            .font(.headline)
                        Spacer()
                        Text(state.identityState == .mismatch ? "IDENTITY MISMATCH" : state.connection.label)
                            .font(.caption.bold())
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(state.identityState == .mismatch ? Color.red : connectionColor))
                            .foregroundStyle(.white)
                    }
                    HStack(spacing: 5) {
                        if state.identityState == .mismatch {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.red)
                        }
                        Text(state.identityState.label)
                            .foregroundStyle(state.identityState == .mismatch ? Color.red : Color.secondary)
                    }
                    .font(.caption)
                }
                .padding(.horizontal)
                .padding(.vertical, 7)
            }
            TabView {
                BoardView()
                    .tabItem {
                        Label("Board", systemImage: "rectangle.grid.1x2")
                    }
                AgentsView()
                    .tabItem {
                        Label("Agents", systemImage: "person.2")
                    }
                OutputsView()
                    .tabItem {
                        Label("Outputs", systemImage: "doc.text")
                    }
                NotificationsView()
                    .tabItem {
                        Label("Notifications", systemImage: "bell")
                    }
                    .badge(state.notificationsUnreadCount)
                SettingsView()
                    .tabItem {
                        Label("Settings", systemImage: "gearshape")
                    }
            }
        }
    }

    private var connectionColor: Color {
        switch state.connection {
        case .live: .green
        case .cached: .orange
        case .offline: .red
        case .simulated: .gray
        }
    }
}
