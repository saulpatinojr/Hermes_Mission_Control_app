import SwiftUI

@main
struct MissionControlApp: App {
    @StateObject private var state = AppState()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(state)
                .preferredColorScheme(preferredColorScheme)
                .task {
                    await state.refresh()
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
