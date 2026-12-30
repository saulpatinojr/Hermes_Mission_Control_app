import SwiftUI

@main
struct MissionControlApp: App {
    @StateObject private var state = AppState()
    @UIApplicationDelegateAdaptor(NativePushAppDelegate.self) private var pushAppDelegate
    @Environment(\.scenePhase) private var scenePhase

    init() {
        let appState = AppState()
        _state = StateObject(wrappedValue: appState)
        NativePushAppDelegate.onDeviceToken = { token in
            Task { await appState.receivePushDeviceToken(token) }
        }
        NativePushAppDelegate.onRegistrationFailure = {
            appState.receivePushRegistrationFailure()
        }
        NativePushAppDelegate.onNotificationTapped = { payload in
            appState.handlePushNotificationTap(payload)
        }
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(state)
                .preferredColorScheme(preferredColorScheme)
                .task {
                    if let isActive = ApplicationActivity.isActive(in: scenePhase) {
                        await state.setApplicationIsActive(isActive)
                    }
                }
                .onChange(of: scenePhase) { phase in
                    guard let isActive = ApplicationActivity.isActive(in: phase) else { return }
                    Task {
                        await state.setApplicationIsActive(isActive)
                    }
                }
        }
    }

    private var preferredColorScheme: ColorScheme? {
        switch state.appearance {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

/// Which scene phases open and close the live connection.
enum ApplicationActivity {
    /// `nil` means keep whatever is running. `.inactive` is a short look at
    /// Control Center, a notification or the app switcher: the app is still
    /// on screen, and leaving it for real always reaches `.background`.
    static func isActive(in phase: ScenePhase) -> Bool? {
        switch phase {
        case .active: return true
        case .background: return false
        case .inactive: return nil
        @unknown default: return nil
        }
    }
}
