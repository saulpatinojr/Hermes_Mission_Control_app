import SwiftUI

struct NativeLocalFeaturesSection: View {
    @EnvironmentObject private var state: AppState
    @State private var isForgetConfirmationPresented = false

    var body: some View {
        Section("On-device features") {
            Toggle(
                "Frequently opened",
                isOn: Binding(
                    get: { state.frequentlyOpenedEnabled },
                    set: { state.setFrequentlyOpenedEnabled($0) }))
                .disabled(state.source == .demo)

            Text("Based only on what you open in this app, on this device.")
                .font(.caption)
                .foregroundStyle(.secondary)

            if state.source == .demo {
                Text("Demo never records focus history.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text("Turning this off stops new recording. Existing focus history stays on this device until you forget it.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Toggle("Sounds", isOn: .constant(state.soundsEnabled))
                .disabled(true)
            Text("Not available yet.")
                .font(.caption)
                .foregroundStyle(.secondary)

            Button("Turn off and forget", role: .destructive) {
                isForgetConfirmationPresented = true
            }
        }
        .confirmationDialog(
            NativeLocalFeatureCopy.forgetConfirmationTitle,
            isPresented: $isForgetConfirmationPresented,
            titleVisibility: .visible
        ) {
            Button("Turn off and forget", role: .destructive) {
                state.turnOffAndForgetLocalFeatures()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(NativeLocalFeatureCopy.forgetConfirmationMessage)
        }
    }
}
