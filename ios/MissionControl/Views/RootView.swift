import SwiftUI

/// The app shell keeps the active source visible above every destination.
struct RootView: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(spacing: 0) {
            if state.source == .demo {
                Text("Demo data — not your real board.")
                    .font(.caption.bold())
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .background(demoTint.opacity(0.17))
                    .foregroundStyle(demoTint)
                    .overlay(alignment: .bottom) {
                        Rectangle().fill(demoTint.opacity(0.35)).frame(height: 1)
                    }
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
                            .background(Capsule().fill(state.identityState == .mismatch
                                                        ? Color.red.opacity(0.16)
                                                        : state.connection.badgeFill))
                            .foregroundStyle(state.identityState == .mismatch ? Color.red : Color.primary)
                            .overlay {
                                Capsule().strokeBorder(
                                    state.identityState == .mismatch
                                        ? Color.red.opacity(0.45)
                                        : connectionColor.opacity(0.45),
                                    lineWidth: 0.75)
                            }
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
                    if let title = NativeHumanCopy.eventStreamTitle(state.eventStreamState),
                       let detail = NativeHumanCopy.eventStreamDetail(state.eventStreamState) {
                        HStack(alignment: .top, spacing: 6) {
                            Circle()
                                .fill(state.eventStreamState.semanticTint)
                                .frame(width: 6, height: 6)
                                .padding(.top, 4)
                                .accessibilityHidden(true)
                            Text("\(title). \(detail)")
                                .font(.caption2)
                                .foregroundStyle(state.eventStreamState.semanticTint)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                .padding(.horizontal)
                .padding(.vertical, 7)
            }
            TabView {
                BoardView()
                    .tabItem {
                        Label("Board", systemImage: "rectangle.grid.1x2")
                    }
                LivingOfficeView()
                    .tabItem {
                        Label("Office", systemImage: "building.2")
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
        state.connection.semanticTint
    }

    private var demoTint: Color {
        colorScheme == .dark
            ? Color(red: 1.0, green: 0.66, blue: 0.23)
            : Color(red: 0.58, green: 0.25, blue: 0.02)
    }

}
