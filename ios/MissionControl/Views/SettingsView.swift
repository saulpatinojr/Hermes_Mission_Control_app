import SwiftUI

/// Settings: the data-source picker (Demo axis + saved environments)
/// and the environment registry manager. Tokens are entered here and
/// stored only in the Keychain; the registry record never holds one.
struct SettingsView: View {
    @EnvironmentObject private var state: AppState
    @State private var editorTarget: EditorTarget?
    @State private var pendingRemoval: EnvironmentEntry?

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
                Button("Cancel", role: .cancel) { pendingRemoval = nil }
            } message: { entry in
                Text("Its saved token and cached board are deleted. If it is the active source, the app returns to Demo.")
            }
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
                    Button("Cancel") { dismiss() }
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
