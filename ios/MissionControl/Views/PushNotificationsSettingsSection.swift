import SwiftUI

struct PushNotificationsSettingsSection: View {
    @EnvironmentObject private var state: AppState

    var body: some View {
        Section("Notifications from your agents") {
            Text("Get updates when your agents finish work, get stuck, need your approval, or fail. Task names stay hidden unless you turn them on. Demo never sends notifications.")
                .font(.caption)
                .foregroundStyle(.secondary)

            LabeledContent("Device permission", value: state.pushPermissionState.label)

            Toggle(
                "Allow notifications on this device",
                isOn: Binding(
                    get: { state.pushDeviceEnabled },
                    set: { enabled in
                        Task { await state.setPushDeviceEnabled(enabled) }
                    }))
                .disabled(!state.pushDeviceEnabled && !state.canEnablePushFromSettings)

            if let message = state.pushEnablementMessage {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if let notice = state.pushNotice {
                HStack(alignment: .top) {
                    Text(notice)
                        .font(.caption)
                        .foregroundStyle(.red)
                    Spacer(minLength: 8)
                    Button("Dismiss") { state.clearPushNotice() }
                        .font(.caption)
                }
            }

            if state.pushPermissionState == .off {
                Text("Notifications are off. You can turn them on in Settings on this device.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if state.registry.environments.isEmpty {
                Text("Add and connect to an agent connection before setting up notifications.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            ForEach(state.registry.environments) { entry in
                VStack(alignment: .leading, spacing: 8) {
                    if entry.pairing != nil {
                        // Notifications are original-connections only,
                        // so there is no toggle to offer here.
                        LabeledContent("Notifications for \(entry.name)", value: "Not available")
                        Text("Notifications aren’t available for a connection the computer approved for this device.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Toggle(
                            "Notifications for \(entry.name)",
                            isOn: Binding(
                                get: { state.pushConnectionSettings(for: entry.id).enabled },
                                set: { enabled in
                                    Task { await state.setPushConnectionEnabled(enabled, environmentID: entry.id) }
                                }))

                        LabeledContent(
                            "Status",
                            value: state.pushRegistrationState(for: entry.id).label)

                        ForEach(NativePushNotificationKind.allCases) { kind in
                            Toggle(
                                kind.label,
                                isOn: Binding(
                                    get: {
                                        state.pushConnectionSettings(for: entry.id)
                                            .preferences.isEnabled(for: kind)
                                    },
                                    set: { enabled in
                                        state.setPushKindEnabled(
                                            enabled,
                                            kind: kind,
                                            environmentID: entry.id)
                                    }))
                        }

                        Toggle(
                            "Show task names in notifications",
                            isOn: Binding(
                                get: { state.pushConnectionSettings(for: entry.id).showTaskNames },
                                set: { enabled in
                                    state.setPushTaskNamesEnabled(enabled, environmentID: entry.id)
                                }))

                        Toggle(
                            "Use urgent alerts for approval requests",
                            isOn: Binding(
                                get: {
                                    state.pushConnectionSettings(for: entry.id)
                                        .preferences.timeSensitiveApproval
                                },
                                set: { enabled in
                                    state.setPushApprovalTimeSensitive(
                                        enabled,
                                        environmentID: entry.id)
                                }))
                    }
                }
            }
        }
        .task {
            await state.refreshPushPermissionState()
        }
    }
}
