import SwiftUI

/// Settings in four groups. What only matters when something is wrong lives
/// under Technical details.
struct SettingsView: View {
    @EnvironmentObject private var state: AppState
    @State private var isPairing = false
    @State private var isForgetting = false

    var body: some View {
        NavigationStack {
            ControlRoomPage {
                if let notice = state.pushNotice {
                    VStack(spacing: 8) {
                        PageNotice(text: notice, isProblem: true)
                        Button("OK") { state.clearPushNotice() }
                            .buttonStyle(PanelButtonStyle())
                    }
                }
                whoIsConnected
                agentsAndConnection
                notifications
                thisDevice
                more
            }
            .navigationTitle("Settings")
            .task { await state.refreshPushPermissionState() }
            .task(id: state.source) { await state.loadAddons() }
            .sheet(isPresented: $isPairing) { PairingFlowView() }
            .confirmationDialog(
                NativeLocalFeatureCopy.forgetConfirmationTitle,
                isPresented: $isForgetting,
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

    // MARK: Who is connected

    private var whoIsConnected: some View {
        let model = state.connectionPageModel()
        let isDemo = state.source == .demo
        return HStack(spacing: 12) {
            RobotView(
                look: AgentRoster.look(forAssignee: "cap"),
                mood: isDemo || model.isGood ? .awake : .stuck,
                cell: 2)
            VStack(alignment: .leading, spacing: 2) {
                Text(isDemo ? "Demo" : state.activeEnvironmentName)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(ControlRoomColor.ink)
                Text(isDemo ? "Sample tasks, not your real board" : permissionWords)
                    .font(.footnote)
                    .foregroundStyle(ControlRoomColor.secondaryInk)
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            WorkTag(
                isDemo ? "Demo" : model.isGood ? "Connected" : "Not connected",
                tone: isDemo ? .quiet : model.isGood ? .working : .stuck)
                .fixedSize()
        }
        .padding(14)
        .controlRoomPanel()
        .accessibilityElement(children: .combine)
    }

    private var permissionWords: String {
        guard let entry = state.activeEnvironment else { return "Connect your computer to begin" }
        if entry.pairing?.scope == .read { return "You can view, not change" }
        return entry.verifiedCapabilities == nil
            ? "You can view. Changes aren’t allowed yet"
            : "You can view and make changes"
    }

    // MARK: Agents and connection

    private var agentsAndConnection: some View {
        PageSection("Agents and connection") {
            VStack(spacing: 0) {
                SettingsLink("Connection", value: state.connectionPageModel().title) { ConnectionPage() }
                if let entry = state.activeEnvironment, entry.pairing?.scope != .read {
                    PanelDivider()
                    SettingsLink(
                        "Making changes",
                        value: entry.verifiedCapabilities == nil ? "Not allowed yet" : "Allowed"
                    ) { TechnicalDetailsPage() }
                }
                ForEach(state.registry.environments.filter { state.source != .environment(id: $0.id) }) { entry in
                    PanelDivider()
                    SettingsButton("Use \(entry.name)") { state.selectEnvironment(id: entry.id) }
                }
                PanelDivider()
                SettingsButton(
                    state.registry.environments.isEmpty ? "Connect your computer" : "Connect another computer"
                ) { isPairing = true }
                if state.source != .demo {
                    PanelDivider()
                    SettingsButton("Demo", value: "Try sample tasks") { state.selectDemo() }
                }
            }
            .controlRoomPanel()
        }
    }

    // MARK: Notifications

    @ViewBuilder
    private var notifications: some View {
        PageSection("Notifications") {
            if state.source != .demo, let entry = state.activeEnvironment {
                let settings = state.pushConnectionSettings(for: entry.id)
                let isOn = state.pushDeviceEnabled && settings.enabled
                VStack(spacing: 0) {
                    SettingsToggle(
                        "Notifications",
                        words: isOn || state.canEnablePushFromSettings
                            ? state.notificationFacts.words
                            : "They can be turned on once the board is connected",
                        isOn: Binding(
                            get: { isOn },
                            set: { on in Task { await turnNotifications(on: on, for: entry.id) } }))
                        .disabled(!isOn && !state.canEnablePushFromSettings)
                    if state.pushPermissionState == .off {
                        PanelDivider()
                        PanelWords("This device blocks them. Allow them for Mission Control in the Settings app.")
                    }
                    if isOn {
                        PanelDivider()
                        kind("Needs your approval", [.needsApproval], settings, entry.id)
                        PanelDivider()
                        kind("Stuck or failed", [.stuck, .failed], settings, entry.id)
                        PanelDivider()
                        kind("Finished", [.finished], settings, entry.id)
                        PanelDivider()
                        SettingsToggle(
                            "Show task names",
                            words: "They can be read on the lock screen",
                            isOn: Binding(
                                get: { state.pushConnectionSettings(for: entry.id).showTaskNames },
                                set: { state.setPushTaskNamesEnabled($0, environmentID: entry.id) }))
                    }
                    PanelDivider()
                    SettingsLink("All notification settings") {
                        Form { PushNotificationsSettingsSection() }
                            .navigationTitle("Notifications")
                            .navigationBarTitleDisplayMode(.inline)
                    }
                }
                .controlRoomPanel()
            } else {
                PanelText("The demo never sends any. Connect your computer to turn them on.", isQuiet: true)
            }
        }
    }

    private func kind(
        _ title: String,
        _ kinds: [NativePushNotificationKind],
        _ settings: NativePushConnectionSettings,
        _ environmentID: String
    ) -> some View {
        SettingsToggle(
            title,
            isOn: Binding(
                get: { kinds.contains { settings.preferences.isEnabled(for: $0) } },
                set: { on in
                    for kind in kinds {
                        state.setPushKindEnabled(on, kind: kind, environmentID: environmentID)
                    }
                }))
    }

    private func turnNotifications(on: Bool, for environmentID: String) async {
        if on {
            if !state.pushDeviceEnabled { await state.setPushDeviceEnabled(true) }
            await state.setPushConnectionEnabled(true, environmentID: environmentID)
        } else {
            // Only this connection; another one keeps its own choice.
            await state.setPushConnectionEnabled(false, environmentID: environmentID)
        }
    }

    // MARK: This device

    private var thisDevice: some View {
        PageSection(DeviceWord.this) {
            VStack(spacing: 0) {
                HStack {
                    Text("Light or dark")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(ControlRoomColor.ink)
                    Spacer(minLength: 8)
                    Picker("Light or dark", selection: Binding(
                        get: { state.appearance },
                        set: { state.setAppearance($0) }
                    )) {
                        ForEach(AppAppearance.allCases) { appearance in
                            Text(appearance == .system ? "Same as the device" : appearance.label)
                                .tag(appearance)
                        }
                    }
                    .labelsHidden()
                    .tint(ControlRoomColor.secondaryInk)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                PanelDivider()
                SettingsToggle(
                    "Remember what I open often",
                    words: "Only what you open in this app, kept on this device",
                    isOn: Binding(
                        get: { state.frequentlyOpenedEnabled },
                        set: { state.setFrequentlyOpenedEnabled($0) }))
                    .disabled(state.source == .demo)
                if state.frequentlyOpenedEnabled || state.source != .demo {
                    PanelDivider()
                    SettingsButton("Turn off and forget") { isForgetting = true }
                }
                PanelDivider()
                PanelWords("Movement follows the device’s own “Reduce Motion” setting. The app makes no sounds.")
            }
            .controlRoomPanel()
        }
    }

    // MARK: More

    private var more: some View {
        PageSection("More") {
            VStack(spacing: 0) {
                if state.source != .demo {
                    SettingsLink(
                        "Add-ons on your computer",
                        value: state.addonsSnapshot.flatMap {
                            $0.sourceIsUnknown ? nil : "\($0.officialInstalledAddons.count)"
                        }
                    ) {
                        Form { NativeAddonsSection() }
                            .navigationTitle("Add-ons")
                            .navigationBarTitleDisplayMode(.inline)
                    }
                    PanelDivider()
                }
                SettingsLink("Technical details") { TechnicalDetailsPage() }
            }
            .controlRoomPanel()
        }
    }
}

// MARK: - Rows

private struct SettingsRowLabel: View {
    let title: String
    let value: String?

    var body: some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.body.weight(.semibold))
                .foregroundStyle(ControlRoomColor.ink)
            Spacer(minLength: 8)
            if let value {
                Text(value)
                    .font(.subheadline)
                    .foregroundStyle(ControlRoomColor.secondaryInk)
                    .multilineTextAlignment(.trailing)
            }
            PanelChevron()
        }
        .multilineTextAlignment(.leading)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }
}

private struct SettingsLink<Destination: View>: View {
    let title: String
    let value: String?
    let destination: () -> Destination

    init(_ title: String, value: String? = nil, @ViewBuilder destination: @escaping () -> Destination) {
        self.title = title
        self.value = value
        self.destination = destination
    }

    var body: some View {
        NavigationLink {
            destination()
        } label: {
            SettingsRowLabel(title: title, value: value)
        }
        .buttonStyle(.plain)
    }
}

private struct SettingsButton: View {
    let title: String
    let value: String?
    let action: () -> Void

    init(_ title: String, value: String? = nil, action: @escaping () -> Void) {
        self.title = title
        self.value = value
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            SettingsRowLabel(title: title, value: value)
        }
        .buttonStyle(.plain)
    }
}

private struct SettingsToggle: View {
    let title: String
    let words: String?
    @Binding var isOn: Bool

    init(_ title: String, words: String? = nil, isOn: Binding<Bool>) {
        self.title = title
        self.words = words
        _isOn = isOn
    }

    var body: some View {
        Toggle(isOn: $isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(ControlRoomColor.ink)
                if let words {
                    Text(words)
                        .font(.footnote)
                        .foregroundStyle(ControlRoomColor.secondaryInk)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .tint(ControlRoomColor.accent)
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }
}

private struct PanelWords: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(ControlRoomColor.secondaryInk)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
