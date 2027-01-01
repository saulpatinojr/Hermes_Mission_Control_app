import SwiftUI

enum NativeWriteFormKind: Equatable {
    case comment
    case hold

    var action: NativeWriteAction {
        switch self {
        case .comment: return .comment
        case .hold: return .hold
        }
    }

    var title: String { action.label }

    var confirmationTitle: String {
        switch self {
        case .comment: return "Add this note"
        case .hold: return "Mark this task stuck"
        }
    }

    var confirmationButtonTitle: String {
        switch self {
        case .comment: return "Add note"
        case .hold: return "Mark stuck"
        }
    }

    var isDestructive: Bool {
        if case .hold = self { return true }
        return false
    }
}

struct NativeWriteForm: Identifiable {
    let kind: NativeWriteFormKind
    let task: HermesRequest?
    let environmentID: String
    let environmentName: String

    var id: String {
        "\(kind.title)-\(environmentID)-\(task?.id ?? "new")"
    }
}

struct TaskWriteFormView: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.dismiss) private var dismiss

    let form: NativeWriteForm

    @State private var text = ""
    @State private var showingConfirmation = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Connection") {
                    Text(form.environmentName)
                }

                inputFields

                if !state.canWrite(form.kind.action) {
                    Section {
                        Text(state.writeReadinessMessage)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                if let writeError = state.writeError {
                    Section("Action didn’t go through") {
                        NativeErrorDisclosure(
                            summary: "Couldn't complete this action.",
                            details: writeError)
                    }
                }

                if let writeNotice = state.writeNotice {
                    Section("Result") {
                        NativeErrorDisclosure(
                            summary: "The connection replied.",
                            details: writeNotice,
                            isError: false)
                    }
                }

                Section {
                    Button("Review and confirm") {
                        showingConfirmation = true
                    }
                    .disabled(
                        !state.canWrite(form.kind.action)
                            || state.isWriting
                            || state.writeNotice != nil
                            || !inputIsValid)
                }
            }
            .navigationTitle(form.kind.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Close") { dismiss() }
                }
            }
            .confirmationDialog(
                "\(form.kind.confirmationTitle) on \(form.environmentName)?",
                isPresented: $showingConfirmation,
                titleVisibility: .visible
            ) {
                Button(
                    form.kind.confirmationButtonTitle,
                    role: form.kind.isDestructive ? .destructive : nil
                ) {
                    Task { await submit() }
                }
                Button("Close", role: .cancel) { showingConfirmation = false }
            } message: {
                Text("This action will be sent to \(form.environmentName).")
            }
            .onAppear {
                state.clearWriteFeedback()
            }
        }
    }

    @ViewBuilder
    private var inputFields: some View {
        switch form.kind {
        case .comment:
            Section("Note") {
                TextEditor(text: $text)
                    .frame(minHeight: 120)
                    .accessibilityLabel("Comment")
                Text("Agents read notes when work next starts on this task. A note won’t interrupt work already underway, and we can’t tell whether it was followed.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        case .hold:
            Section("Why mark it stuck?") {
                TextEditor(text: $text)
                    .frame(minHeight: 100)
                    .accessibilityLabel("Why mark it stuck?")
            }
        }
    }

    private var inputIsValid: Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    @MainActor
    private func submit() async {
        switch form.kind {
        case .comment:
            guard let task = form.task else { return }
            await state.addComment(taskID: task.id, text: text, environmentID: form.environmentID)
        case .hold:
            guard let task = form.task else { return }
            await state.holdTask(taskID: task.id, reason: text, environmentID: form.environmentID)
        }
    }
}

enum NativeTaskConfirmationAction {
    case withdraw
    case stop

    var label: String {
        switch self {
        case .withdraw: return "Put away"
        case .stop: return "Stop work"
        }
    }

    var writeAction: NativeWriteAction {
        switch self {
        case .withdraw: return .withdraw
        case .stop: return .stop
        }
    }

    func prompt(taskTitle: String, environmentName: String) -> String {
        switch self {
        case .withdraw: return "Put “\(taskTitle)” away on \(environmentName)?"
        case .stop: return "Stop work on “\(taskTitle)” for \(environmentName)?"
        }
    }
}

struct NativeTaskConfirmation: Identifiable {
    let action: NativeTaskConfirmationAction
    let task: HermesRequest
    let environmentID: String
    let environmentName: String

    var id: String { "\(action.label)-\(environmentID)-\(task.id)" }
}
