import SwiftUI

/// Settings: the data-source picker (Demo axis + saved environments)
/// and the environment registry manager. Tokens are entered here and
/// stored only in the Keychain; the registry record never holds one.
struct SettingsView: View {
    @EnvironmentObject private var state: AppState
    @State private var editorTarget: EditorTarget?
    @State private var pendingRemoval: EnvironmentEntry?
    @State private var isEnableConfirmationPresented = false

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

                Section("Data source") {
                    sourceRow(title: "Demo", subtitle: "Simulated data — no bridge is contacted", isSelected: state.source == .demo) {
                        state.selectDemo()
                    }
                    ForEach(state.registry.environments) { entry in
                        sourceRow(
                            title: entry.name,
                            subtitle: entry.bridgeUrl,
                            isSelected: state.source == .environment(id: entry.id)
                        ) {
                            state.selectEnvironment(id: entry.id)
                        }
                    }
                }

                if let entry = state.activeEnvironment {
                    Section("Bridge verification · \(entry.name)") {
                        LabeledContent("Bridge URL", value: entry.bridgeUrl)
                        LabeledContent("Connection", value: state.connection.label)
                        LabeledContent("Saved token", value: state.hasToken(for: entry.id) ? "Present" : "Missing")
                        if let identity = state.bridgeIdentity {
                            LabeledContent("Bridge identity", value: identity.name)
                            LabeledContent("Identity ID", value: identity.id)
                        } else {
                            LabeledContent("Bridge identity", value: state.identityState.label)
                        }

                        prerequisiteRow("LIVE connection", passed: state.connection == .live)
                        prerequisiteRow(
                            "Stored bridge identity matches",
                            passed: entry.identity != nil
                                && state.identityState == .verified
                                && state.bridgeIdentity?.id == entry.identity?.id)
                        prerequisiteRow("Token saved on this device", passed: state.hasToken(for: entry.id))
                        if let blocker = state.verificationBlocker {
                            Text("Blocked: \(blocker)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        Button("Refresh connection status") {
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
                                    Label("Checking read routes…", systemImage: "hourglass")
                                } else {
                                    Label("Verify & enable controls", systemImage: "checkmark.shield")
                                }
                            }
                            .disabled(state.isVerifyingReads)
                        } else if entry.verifiedCapabilities == nil && state.isVerifyingReads {
                            Label("Checking read routes…", systemImage: "hourglass")
                        }

                        if let report = state.readVerificationReport, report.environmentID == entry.id {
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
                                Text("The identity, board, and agents checks must all pass. No capabilities were enabled.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            } else {
                                if !report.eventsAvailable {
                                    Text("The board-events check failed. Event and notification reads will remain disabled.")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                if !report.outputsAvailable {
                                    Text("The output-list check failed. Output listing and previews will remain disabled.")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }

                        if let verified = entry.verifiedCapabilities {
                            Text(state.identityState == .verified
                                 ? "Owner-enabled posture · verified \(verified.verifiedAt)"
                                 : "A capability record exists, but effective controls remain read-only until identity is verified.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Button("Return to read-only", role: .destructive) {
                                state.returnToReadOnly()
                            }
                        } else {
                            Text("Read-only posture. No write or output controls are enabled.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Section("Environments") {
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
                            Text(entry.bridgeUrl)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(state.hasToken(for: entry.id) ? "Token saved in Keychain" : "No token saved")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            if let identity = entry.identity {
                                Text("Bridge identity: \(identity.name)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            } else {
                                Text("Bridge identity not recorded yet")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    Button {
                        editorTarget = .add
                    } label: {
                        Label("Add environment", systemImage: "plus")
                    }
                }

                Section {
                    Text("New environments start in read posture: board reads only, no write controls, until the environment earns its own verified capability set. Editing an environment's URL or token resets its recorded identity and verified capabilities.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Settings")
            .sheet(item: $editorTarget) { target in
                switch target {
                case .add:
                    EnvironmentEditorView(entry: nil)
                case .edit(let entry):
                    EnvironmentEditorView(entry: entry)
                }
            }
            .confirmationDialog(
                "Remove this environment?",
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
                Text("Its saved token and cached board are deleted. If it is the active source, the app returns to Demo.")
            }
            .confirmationDialog(
                "Enable controls for \(state.activeEnvironmentName)?",
                isPresented: $isEnableConfirmationPresented,
                titleVisibility: .visible
            ) {
                Button("Enable listed controls") {
                    state.enableVerifiedCapabilities()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(enableConfirmationMessage)
            }
        }
    }

    private var enableConfirmationMessage: String {
        guard let report = state.readVerificationReport else {
            return "No read verification is available."
        }
        var enabled = [
            "New Request", "Comment", "Hold", "Approve & resume",
            "Reassign", "Withdraw", "Stop",
        ]
        if report.eventsAvailable { enabled.append("board events") }
        if report.outputsAvailable { enabled.append("outputs list and preview") }
        let reads = report.eventsAvailable
            ? "Board, agents, run history, and board-events reads remain available."
            : "Board, agents, and run-history reads remain available; board-events reads stay off."
        let outputs = report.outputsAvailable
            ? "Output listing and previews will be enabled."
            : "Output listing and previews stay off because that read check did not pass."
        return "For \(state.activeEnvironmentName), enable: \(enabled.joined(separator: ", ")). \(reads) \(outputs) Write routes were not exercised during verification. Enablement is your explicit decision for an identity-verified bridge implementing the verified contract. Each write still requires its own confirmation."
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

/// Add/edit form for one environment. The token field is write-only:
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

    init(entry: EnvironmentEntry?) {
        self.entry = entry
        _name = State(initialValue: entry?.name ?? "")
        _bridgeUrl = State(initialValue: entry?.bridgeUrl ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Environment") {
                    TextField("Name", text: $name)
                        .textInputAutocapitalization(.words)
                    TextField("Bridge URL", text: $bridgeUrl)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                }
                Section("Bridge token") {
                    SecureField(entry == nil ? "Token" : "Token (blank keeps the saved token)", text: $token)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Text("Stored in the Keychain on this device only. It is sent as the X-Bridge-Token header and never placed in the URL.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle(entry == nil ? "Add environment" : "Edit environment")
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
            errorMessage = "Give the environment a name."
            return
        }
        do {
            _ = try normalizeBridgeURL(bridgeUrl)
        } catch let error as BridgeError {
            errorMessage = error.description
            return
        } catch {
            errorMessage = error.localizedDescription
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
