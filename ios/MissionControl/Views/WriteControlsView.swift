import SwiftUI

enum NativeWriteFormKind: Equatable {
    case newRequest
    case comment
    case hold
    case approveAndResume
    case reassign

    var action: NativeWriteAction {
        switch self {
        case .newRequest: return .create
        case .comment: return .comment
        case .hold: return .hold
        case .approveAndResume: return .approveAndResume
        case .reassign: return .reassign
        }
    }

    var title: String { action.label }

    var confirmationTitle: String {
        switch self {
        case .newRequest: return "Create this task"
        case .comment: return "Add this note"
        case .hold: return "Mark this task stuck"
        case .approveAndResume: return "Approve and continue this task"
        case .reassign: return "Change this task’s assignee"
        }
    }

    var confirmationButtonTitle: String {
        switch self {
        case .newRequest: return "Create task"
        case .comment: return "Add note"
        case .hold: return "Mark stuck"
        case .approveAndResume: return "Approve and continue"
        case .reassign: return "Change assignee"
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

    @State private var requestTitle = ""
    @State private var assignee = ""
    @State private var tenant = ""
    @State private var text = ""
    @State private var idempotencyKey = UUID().uuidString
    @State private var hasAttemptedSubmission = false
    @State private var showingConfirmation = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Connection") {
                    Text(form.environmentName)
                }

                inputFields

                if form.kind == .newRequest && hasAttemptedSubmission {
                    Section {
                        Text("If you try again, the same task details are used.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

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
                    hasAttemptedSubmission = true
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
        case .newRequest:
            Section("New task") {
                TextField("Title", text: $requestTitle)
                    .disabled(hasAttemptedSubmission)
                TextField("Assignee", text: $assignee)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .disabled(hasAttemptedSubmission)
                TextField("Workspace (optional)", text: $tenant)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .disabled(hasAttemptedSubmission)
            }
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
        case .approveAndResume:
            Section("Review note") {
                TextEditor(text: $text)
                    .frame(minHeight: 120)
                    .accessibilityLabel("Review note")
                Text("The comment is recorded before the task is resumed.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        case .reassign:
            Section("New agent") {
                TextField("Agent", text: $assignee)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }
        }
    }

    private var inputIsValid: Bool {
        switch form.kind {
        case .newRequest:
            return !requestTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && !assignee.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .comment, .hold, .approveAndResume:
            return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .reassign:
            return !assignee.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    @MainActor
    private func submit() async {
        switch form.kind {
        case .newRequest:
            await state.createRequest(
                title: requestTitle,
                assignee: assignee,
                tenant: tenant,
                idempotencyKey: idempotencyKey,
                environmentID: form.environmentID)
        case .comment:
            guard let task = form.task else { return }
            await state.addComment(taskID: task.id, text: text, environmentID: form.environmentID)
        case .hold:
            guard let task = form.task else { return }
            await state.holdTask(taskID: task.id, reason: text, environmentID: form.environmentID)
        case .approveAndResume:
            guard let task = form.task else { return }
            await state.approveAndResume(taskID: task.id, comment: text, environmentID: form.environmentID)
        case .reassign:
            guard let task = form.task else { return }
            await state.reassignTask(taskID: task.id, assignee: assignee, environmentID: form.environmentID)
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
