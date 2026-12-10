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
        case .newRequest: return "Create this request"
        case .comment: return "Add this comment"
        case .hold: return "Hold this task"
        case .approveAndResume: return "Approve and resume this task"
        case .reassign: return "Reassign this task"
        }
    }

    var confirmationButtonTitle: String {
        switch self {
        case .newRequest: return "Create Request"
        case .comment: return "Add Comment"
        case .hold: return "Hold"
        case .approveAndResume: return "Approve & resume"
        case .reassign: return "Reassign"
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
                Section("Target environment") {
                    Text(form.environmentName)
                }

                inputFields

                if form.kind == .newRequest && hasAttemptedSubmission {
                    Section {
                        Text("Retry reuses the same idempotency key and request values.")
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
                    Section("Write failed") {
                        Text(writeError)
                            .foregroundStyle(.red)
                            .textSelection(.enabled)
                    }
                }

                if let writeNotice = state.writeNotice {
                    Section("Bridge response") {
                        Text(writeNotice)
                            .foregroundStyle(.green)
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
            Section("Request") {
                TextField("Title", text: $requestTitle)
                    .disabled(hasAttemptedSubmission)
                TextField("Assignee", text: $assignee)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .disabled(hasAttemptedSubmission)
                TextField("Tenant (optional)", text: $tenant)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .disabled(hasAttemptedSubmission)
            }
        case .comment:
            Section("Comment") {
                TextEditor(text: $text)
                    .frame(minHeight: 120)
                    .accessibilityLabel("Comment")
            }
        case .hold:
            Section("Hold reason") {
                TextEditor(text: $text)
                    .frame(minHeight: 100)
                    .accessibilityLabel("Hold reason")
            }
        case .approveAndResume:
            Section("Review comment") {
                TextEditor(text: $text)
                    .frame(minHeight: 120)
                    .accessibilityLabel("Approval comment")
                Text("The comment is recorded before the task is resumed.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        case .reassign:
            Section("New assignee") {
                TextField("Assignee", text: $assignee)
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
        case .withdraw: return "Withdraw"
        case .stop: return "Stop"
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
        case .withdraw: return "Withdraw “\(taskTitle)” on \(environmentName)?"
        case .stop: return "Stop “\(taskTitle)” on \(environmentName)?"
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

struct RequestDetailView: View {
    @EnvironmentObject private var state: AppState

    let task: HermesRequest

    @State private var writeForm: NativeWriteForm?
    @State private var pendingConfirmation: NativeTaskConfirmation?

    var body: some View {
        List {
            Section("Request") {
                LabeledContent("Status", value: task.status.label)
                LabeledContent("Assignee", value: task.assignee)
                if task.tenant != "default" {
                    LabeledContent("Tenant", value: task.tenant)
                }
                if !task.createdAt.isEmpty {
                    LabeledContent("Created", value: task.createdAt)
                }
                if !task.body.isEmpty {
                    Text(task.body)
                        .textSelection(.enabled)
                }
            }

            Section("Actions") {
                if state.source == .demo {
                    Text(state.writeReadinessMessage)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else {
                    if state.capabilities.requests.comment {
                        actionButton(.comment, task: task)
                    }
                    if state.capabilities.requests.block {
                        actionButton(.hold, task: task)
                    }
                    if state.capabilities.requests.comment && state.capabilities.requests.unblock {
                        actionButton(.approveAndResume, task: task)
                    }
                    if state.capabilities.requests.reassign {
                        actionButton(.reassign, task: task)
                    }
                    if state.capabilities.requests.archive {
                        directActionButton(.withdraw)
                    }
                    if task.status == .running && state.capabilities.execution.stop {
                        directActionButton(.stop)
                    }

                    let taskActions: [NativeWriteAction] = [
                        .comment, .hold, .approveAndResume, .reassign, .withdraw, .stop,
                    ]
                    if !taskActions.contains(where: { state.canWrite($0) }) {
                        Text(state.writeReadinessMessage)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                if let writeError = state.writeError {
                    Text(writeError)
                        .font(.callout)
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                }
                if let writeNotice = state.writeNotice {
                    Text(writeNotice)
                        .font(.callout)
                        .foregroundStyle(.green)
                }
            }
        }
        .navigationTitle(task.title)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $writeForm) { form in
            TaskWriteFormView(form: form)
                .environmentObject(state)
        }
        .confirmationDialog(
            pendingConfirmation?.action.prompt(
                taskTitle: task.title,
                environmentName: pendingConfirmation?.environmentName ?? state.activeEnvironmentName) ?? "",
            isPresented: Binding(
                get: { pendingConfirmation != nil },
                set: { if !$0 { pendingConfirmation = nil } }),
            titleVisibility: .visible
        ) {
            if let pendingConfirmation {
                Button(pendingConfirmation.action.label, role: .destructive) {
                    let confirmation = pendingConfirmation
                    self.pendingConfirmation = nil
                    Task { await perform(confirmation) }
                }
            }
            Button("Close", role: .cancel) { pendingConfirmation = nil }
        } message: {
            if let pendingConfirmation {
                Text("This action will be sent to \(pendingConfirmation.environmentName).")
            }
        }
    }

    @ViewBuilder
    private func actionButton(_ kind: NativeWriteFormKind, task: HermesRequest) -> some View {
        Button(kind.action.label) {
            guard state.canWrite(kind.action), let environment = state.activeEnvironment else { return }
            state.clearWriteFeedback()
            writeForm = NativeWriteForm(
                kind: kind,
                task: task,
                environmentID: environment.id,
                environmentName: environment.name)
        }
        .disabled(!state.canWrite(kind.action) || state.isWriting)
    }

    private func directActionButton(_ action: NativeTaskConfirmationAction) -> some View {
        Button(action.label, role: .destructive) {
            guard state.canWrite(action.writeAction), let environment = state.activeEnvironment else { return }
            state.clearWriteFeedback()
            pendingConfirmation = NativeTaskConfirmation(
                action: action,
                task: task,
                environmentID: environment.id,
                environmentName: environment.name)
        }
        .disabled(!state.canWrite(action.writeAction) || state.isWriting)
    }

    @MainActor
    private func perform(_ confirmation: NativeTaskConfirmation) async {
        switch confirmation.action {
        case .withdraw:
            await state.withdrawTask(taskID: confirmation.task.id, environmentID: confirmation.environmentID)
        case .stop:
            await state.stopTask(taskID: confirmation.task.id, environmentID: confirmation.environmentID)
        }
    }
}
