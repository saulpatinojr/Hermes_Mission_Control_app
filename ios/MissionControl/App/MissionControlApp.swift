import SwiftUI

@main
struct MissionControlApp: App {
    @StateObject private var state = AppState()
    @Environment(\.scenePhase) private var scenePhase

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
