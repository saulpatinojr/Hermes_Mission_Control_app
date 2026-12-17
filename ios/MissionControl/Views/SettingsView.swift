import SwiftUI

/// Settings: the data-source picker (Demo axis + saved environments)
/// and the environment registry manager. Tokens are entered here and
/// stored only in the Keychain; the registry record never holds one.
struct SettingsView: View {
    @EnvironmentObject private var state: AppState
    @State private var editorTarget: EditorTarget?
    @State private var pendingRemoval: EnvironmentEntry?
    @State private var isEnableConfirmationPresented = false
    @State private var isPairingPresented = false

    private enum EditorTarget: Identifiable {
        case add
        case edit(EnvironmentEntry)

        var id: String {
            switch self {
            case .add: return "add"
            case .edit(let entry): return "edit-\(entry.id)"
            }
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Appearance") {
                    Picker("Color scheme", selection: Binding(
                        get: { state.appearance },
                        set: { state.setAppearance($0) }
                    )) {
                        ForEach(AppAppearance.allCases) { appearance in
                            Text(appearance.label).tag(appearance)
                        }
                    }
                }

                NativeLocalFeaturesSection()
                PushNotificationsSettingsSection()

                Section("Where your agents run") {
                    sourceRow(title: "Demo", subtitle: "Demo data — not your real board", isSelected: state.source == .demo) {
                        state.selectDemo()
                    }
                    ForEach(state.registry.environments) { entry in
                        sourceRow(
                            title: entry.name,
                            subtitle: "Saved agent connection",
                            isSelected: state.source == .environment(id: entry.id)
                        ) {
                            state.selectEnvironment(id: entry.id)
                        }
                    }
                }

                NativeAddonsSection()

                if let entry = state.activeEnvironment {
                    Section(entry.pairing?.scope == .read ? "Documents for \(entry.name)" : "Allow changes for \(entry.name)") {
                        LabeledContent(
                            "Connection status",
                            value: NativeStatusPresentation.derive(
                                connection: state.connection,
                                eventStream: state.eventStreamState).badgeTitle)
                        if entry.pairing == nil {
                            LabeledContent("Access token", value: state.hasToken(for: entry.id) ? "Saved" : "Not saved")
                        } else {
                            LabeledContent("Approved by the computer", value: state.hasToken(for: entry.id) ? "Yes" : "No")
                        }

                        prerequisiteRow("Connected to your agents", passed: state.connection == .live)
                        prerequisiteRow(
                            "Connection matches the identity saved here",
                            passed: entry.identity != nil
                                && state.identityState == .verified
                                && state.bridgeIdentity?.id == entry.identity?.id)
                        prerequisiteRow(
                            entry.pairing == nil
                                ? "Access token saved on this device"
                                : "This device was approved by the computer",
                            passed: state.hasToken(for: entry.id))
                        if let blocker = state.verificationBlocker {
                            Text(entry.pairing?.scope == .read ? "Not ready yet: \(blocker)" : "Changes aren’t allowed yet: \(blocker)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        Button("Check connection") {
                            Task { await state.refresh() }
                        }
                        .disabled(state.isRefreshing || state.isWriting)

                        if entry.verifiedCapabilities == nil && state.canStartCapabilityVerification {
                            Button {
                                Task {
                                    await state.verifyReadsForEnablement()
                                    isEnableConfirmationPresented = state.canEnableVerifiedCapabilities
                                }
                            } label: {
                                if state.isVerifyingReads {
                                    Label("Checking the connection…", systemImage: "hourglass")
                                } else {
                                    Label(entry.pairing?.scope == .read ? "Check connection and show documents" : "Check connection and allow changes", systemImage: "checkmark.shield")
                                }
                            }
                            .disabled(state.isVerifyingReads)
                        } else if entry.verifiedCapabilities == nil && state.isVerifyingReads {
                            Label("Checking the connection…", systemImage: "hourglass")
                        }

                        if let notice = state.bridgeProtocol?.notice {
                            Label(notice, systemImage: "arrow.triangle.2.circlepath")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }

                        DisclosureGroup("Details") {
                            LabeledContent("Connection address", value: entry.bridgeUrl)
                            if let protocolStatus = state.bridgeProtocol {
                                LabeledContent("Connection software version", value: protocolStatus.versionLabel)
                            }
                            if let identity = state.bridgeIdentity {
                                LabeledContent("Agent connection identity", value: identity.name)
                                LabeledContent("Identity ID", value: identity.id)
                            } else {
                                LabeledContent("Agent connection identity", value: state.identityState.label)
                            }
                            if let report = state.readVerificationReport,
                               report.environmentID == entry.id {
                                ForEach(report.results) { result in
                                    HStack(alignment: .top, spacing: 8) {
                                        Image(systemName: result.outcome.passed
                                              ? "checkmark.circle.fill"
                                              : (result.outcome.label == "Failed" ? "xmark.circle.fill" : "minus.circle"))
                                            .foregroundStyle(probeColor(result.outcome))
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text("\(result.probe.label) · \(result.outcome.label)")
                                                .font(.subheadline)
                                            Text(result.outcome.detail)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                }
                                if !report.coreReadsPassed {
                                    Text("The connection, work board, and agent list must match first.")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                } else {
                                    if !report.eventsAvailable {
                                        Text("Couldn't load recent activity, so it will stay off.")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    if !report.outputsAvailable {
                                        Text("Couldn't load documents, so the document list and previews will stay off.")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }

                        if let verified = entry.verifiedCapabilities {
                            Text(verifiedSummary(entry, verifiedAt: verified.verifiedAt))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Button(entry.pairing?.scope == .read ? "Turn off documents" : "Return to view-only", role: .destructive) {
                                state.returnToReadOnly()
                            }
                        } else {
                            Text(entry.pairing?.scope == .read ? "The computer approved viewing only. Check the connection to show documents here too, if the computer offers them." : "You can view this work board, but not change it until you allow changes.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Section("Connections") {
                    ForEach(state.registry.environments) { entry in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text(entry.name)
                                Spacer()
                                Button("Edit") { editorTarget = .edit(entry) }
                                    .buttonStyle(.borderless)
                                Button(role: .destructive) {
                                    pendingRemoval = entry
                                } label: {
                                    Image(systemName: "trash")
                                }
                                .buttonStyle(.borderless)
                            }
                            Text(connectionDetail(entry))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            if let identity = entry.identity {
                                Text("Agent connection: \(identity.name)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            } else {
                                Text("Agent connection identity not saved yet")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    Button {
                        isPairingPresented = true
                    } label: {
                        Label(PairingFlowModel.title, systemImage: "qrcode.viewfinder")
                    }
                    Button {
                        editorTarget = .add
                    } label: {
                        Label("Add connection", systemImage: "plus")
                    }
                }

                Section {
                    Text("New connections start in view-only mode. To allow changes, check that the connection matches the saved identity and can load the work board and agent list. Recent activity and documents appear only when the connection provides them. If you change the connection address or access token, check the connection again before making changes.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Settings")
            .task(id: state.source) {
                await state.loadAddons()
            }
            .sheet(isPresented: $isPairingPresented) {
                PairingFlowView()
            }
            .sheet(item: $editorTarget) { target in
                switch target {
                case .add:
                    EnvironmentEditorView(entry: nil)
                case .edit(let entry):
                    EnvironmentEditorView(entry: entry)
                }
            }
            .confirmationDialog(
                "Remove this connection?",
                isPresented: Binding(
                    get: { pendingRemoval != nil },
                    set: { if !$0 { pendingRemoval = nil } }),
                presenting: pendingRemoval
            ) { entry in
                Button("Remove \(entry.name)", role: .destructive) {
                    state.removeEnvironment(id: entry.id)
                    pendingRemoval = nil
                }
                Button("Close", role: .cancel) { pendingRemoval = nil }
            } message: { entry in
                Text("Its saved sign-in and saved board are deleted. If it is selected, the app returns to Demo.")
            }
            .confirmationDialog(
                state.activeEnvironment?.pairing?.scope == .read
                    ? "Show documents for \(state.activeEnvironmentName)?"
                    : "Allow changes for \(state.activeEnvironmentName)?",
                isPresented: $isEnableConfirmationPresented,
                titleVisibility: .visible
            ) {
                Button(state.activeEnvironment?.pairing?.scope == .read ? "Show documents" : "Allow changes") {
                    state.enableVerifiedCapabilities()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(enableConfirmationMessage)
            }
        }
    }

    private func verifiedSummary(_ entry: EnvironmentEntry, verifiedAt: String) -> String {
        if entry.pairing?.scope == .read {
            guard state.identityState == .verified else {
                return "Documents aren’t shown until the connection matches the identity saved here."
            }
            return entry.verifiedCapabilities?.flags.outputs.list == true
                ? "Viewing only, documents included · checked \(HumanTimeFormatter.label(verifiedAt))"
                : "Viewing only; documents weren’t available when this was checked · checked \(HumanTimeFormatter.label(verifiedAt))"
        }
        return state.identityState == .verified
            ? "Changes are allowed · checked \(HumanTimeFormatter.label(verifiedAt))"
            : "Changes aren’t allowed until the connection matches the identity saved here."
    }

    private func connectionDetail(_ entry: EnvironmentEntry) -> String {
        if let pairing = entry.pairing {
            return pairing.scope == .read
                ? "Approved by the computer — viewing only"
                : "Approved by the computer"
        }
        return state.hasToken(for: entry.id) ? "Access token saved" : "No access token saved"
    }

    private var enableConfirmationMessage: String {
        guard let report = state.readVerificationReport else {
            return "No connection checks are available."
        }
        if state.activeEnvironment?.pairing?.scope == .read {
            let documents = report.outputsAvailable
                ? "The document list and previews will be available."
                : "The document list and previews stay off because that check didn't pass."
            let activity = report.eventsAvailable
                ? "Recent activity will be available too."
                : "Recent activity stays off."
            return "The computer approved viewing only for this device, and that does not change: nothing here can change the board. \(documents) \(activity) The required connection, work board, and agent checks passed."
        }
        var enabled = [
                "Create task", "Add note", "Mark stuck", "Approve and continue",
            "Change assignee", "Put away", "Stop work",
        ]
        if report.eventsAvailable { enabled.append("recent activity") }
        if report.outputsAvailable { enabled.append("documents and previews") }
        let reads = report.eventsAvailable
            ? "You can view the work board, agent list, work history, and recent activity."
            : "You can view the work board, agent list, and work history; recent activity stays off."
        let outputs = report.outputsAvailable
            ? "The document list and previews will be available."
            : "The document list and previews stay off because that check didn't pass."
        return "For \(state.activeEnvironmentName), you can allow these actions: \(enabled.joined(separator: ", ")). \(reads) \(outputs) The required connection, work board, and agent checks passed. We didn’t test the buttons by pressing them. This is your choice for an agent connection that matches the saved identity and supports these actions; each action will still ask you first."
    }

    private func prerequisiteRow(_ title: String, passed: Bool) -> some View {
        HStack(spacing: 7) {
            Image(systemName: passed ? "checkmark.circle.fill" : "exclamationmark.circle")
                .foregroundStyle(passed ? Color.green : Color.secondary)
            Text(title)
                .foregroundStyle(.primary)
        }
        .font(.caption)
    }

    private func probeColor(_ outcome: NativeProbeOutcome) -> Color {
        switch outcome {
        case .passed: .green
        case .failed: .red
        case .skipped: .secondary
        }
    }

    private func sourceRow(title: String, subtitle: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .foregroundStyle(.primary)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if isSelected {
                    Image(systemName: "checkmark")
                        .foregroundStyle(.blue)
                }
            }
        }
    }
}

/// Add/edit form for one connection. The access token field is write-only:
/// it never displays a saved token. Leaving it blank while editing
/// keeps the saved token.
struct EnvironmentEditorView: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.dismiss) private var dismiss

    let entry: EnvironmentEntry?

    @State private var name: String
    @State private var bridgeUrl: String
    @State private var token: String = ""
    @State private var errorMessage: String?
    @State private var errorDetails: String?

    init(entry: EnvironmentEntry?) {
        self.entry = entry
        _name = State(initialValue: entry?.name ?? "")
        _bridgeUrl = State(initialValue: entry?.bridgeUrl ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Connection") {
                    TextField("Name", text: $name)
                        .textInputAutocapitalization(.words)
                    if entry?.pairing == nil {
                        TextField("Connection address", text: $bridgeUrl)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)
                    } else {
                        LabeledContent("Connection address", value: bridgeUrl)
                        Text("The computer approved this device at this address. To use a different address, remove this connection and connect again.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                if entry?.pairing == nil {
                Section("Access token") {
                    SecureField(entry == nil ? "Access token" : "Access token (blank keeps the saved one)", text: $token)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Text("Saved securely on this device. It is sent only when connecting and is never added to the connection address.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                }
                if let errorMessage {
                    Section {
                        NativeErrorDisclosure(
                            summary: errorMessage,
                            details: errorDetails ?? errorMessage)
                    }
                }
            }
            .navigationTitle(entry == nil ? "Add connection" : "Edit connection")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                }
            }
        }
    }

    private func save() {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            errorMessage = "Give this connection a name."
            errorDetails = errorMessage
            return
        }
        do {
            _ = try normalizeBridgeURL(bridgeUrl)
        } catch let error as BridgeError {
            errorMessage = "Couldn't save the connection address."
            errorDetails = error.description
            return
        } catch {
            errorMessage = "Couldn't save the connection address."
            errorDetails = error.localizedDescription
            return
        }
        if let entry {
            state.updateEnvironment(
                id: entry.id,
                name: trimmedName,
                bridgeUrl: bridgeUrl.trimmingCharacters(in: .whitespacesAndNewlines),
                token: token.isEmpty ? nil : token)
        } else {
            state.addEnvironment(
                name: trimmedName,
                bridgeUrl: bridgeUrl.trimmingCharacters(in: .whitespacesAndNewlines),
                token: token)
        }
        dismiss()
    }
}
