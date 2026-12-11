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

                NativeLocalFeaturesSection()

                Section("Data source") {
                    sourceRow(title: "Demo", subtitle: "Demo data — not your real board", isSelected: state.source == .demo) {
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

                NativeAddonsSection()

                if let entry = state.activeEnvironment {
                    Section("Controls for \(entry.name)") {
                        LabeledContent("Bridge URL", value: entry.bridgeUrl)
                        LabeledContent(
                            "Connection",
                            value: NativeStatusPresentation.derive(
                                connection: state.connection,
                                eventStream: state.eventStreamState).badgeTitle)
                        LabeledContent("Saved token", value: state.hasToken(for: entry.id) ? "Present" : "Missing")
                        if let identity = state.bridgeIdentity {
                            LabeledContent("Bridge identity", value: identity.name)
                            LabeledContent("Saved identity ID", value: identity.id)
                        } else {
                            LabeledContent("Bridge identity", value: state.identityState.label)
                        }

                        prerequisiteRow("Connected right now", passed: state.connection == .live)
                        prerequisiteRow(
                            "Bridge matches the identity saved here",
                            passed: entry.identity != nil
                                && state.identityState == .verified
                                && state.bridgeIdentity?.id == entry.identity?.id)
                        prerequisiteRow("Token saved here", passed: state.hasToken(for: entry.id))
                        if let blocker = state.verificationBlocker {
                            Text("Can't turn on controls yet: \(blocker)")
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
                                    Label("Checking the bridge…", systemImage: "hourglass")
                                } else {
                                    Label("Check and turn on controls", systemImage: "checkmark.shield")
                                }
                            }
                            .disabled(state.isVerifyingReads)
                        } else if entry.verifiedCapabilities == nil && state.isVerifyingReads {
                            Label("Checking the bridge…", systemImage: "hourglass")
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
                                Text("We need a matching bridge identity, board, and agent list before turning on controls.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            } else {
                                if !report.eventsAvailable {
                                    Text("We couldn't load recent activity, so it will stay off.")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                if !report.outputsAvailable {
                                    Text("We couldn't load the output list, so outputs and previews will stay off.")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }

                        if let verified = entry.verifiedCapabilities {
                            Text(state.identityState == .verified
                                 ? "Controls are on · checked \(HumanTimeFormatter.label(verified.verifiedAt))"
                                 : "Controls are off until the bridge matches the identity saved here.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Button("Go back to view-only", role: .destructive) {
                                state.returnToReadOnly()
                            }
                        } else {
                            Text("This board is view-only until you turn on controls.")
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
                    Text("New environments start with a view-only board. To turn on controls, check that the bridge matches this environment and can return the board and agent list. Recent activity and outputs turn on only if their checks pass. Editing the URL or token clears these checks.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Settings")
            .task(id: state.source) {
                await state.loadAddons()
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
                "Turn on controls for \(state.activeEnvironmentName)?",
                isPresented: $isEnableConfirmationPresented,
                titleVisibility: .visible
            ) {
                Button("Turn on controls") {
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
            return "No read checks are available."
        }
        var enabled = [
            "New Request", "Comment", "Hold", "Approve & resume",
            "Reassign", "Withdraw", "Stop",
        ]
        if report.eventsAvailable { enabled.append("recent activity") }
        if report.outputsAvailable { enabled.append("output list and previews") }
        let reads = report.eventsAvailable
            ? "You can read the board, agent list, run history, and recent activity."
            : "You can read the board, agent list, and run history; recent activity stays off."
        let outputs = report.outputsAvailable
            ? "The output list and previews will be available."
            : "The output list and previews stay off because that check didn't pass."
        return "For \(state.activeEnvironmentName), turn on: \(enabled.joined(separator: ", ")). \(reads) \(outputs) The required board, agent, and identity checks passed. We didn't test the buttons by pressing them. This is your choice for a bridge whose identity matches and that follows the supported contract; each action will still ask you first."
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
            errorMessage = "We couldn't save this address: \(error.description)"
            return
        } catch {
            errorMessage = "We couldn't save this address: \(error.localizedDescription)"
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
