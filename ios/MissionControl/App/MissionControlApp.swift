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
                    await state.setApplicationIsActive(scenePhase == .active)
                }
                .onChange(of: scenePhase) { phase in
                    Task {
                        await state.setApplicationIsActive(phase == .active)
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
