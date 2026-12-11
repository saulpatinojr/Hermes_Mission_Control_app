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
                    Section("Action didn't go through") {
                        Text("We couldn't complete that action: \(writeError)")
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
                Text("Comments are read when work next starts on this task. They don't interrupt work already running, and we can't confirm they were acted on.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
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

    let requestID: String
    let initialRequest: HermesRequest?

    @State private var writeForm: NativeWriteForm?
    @State private var pendingConfirmation: NativeTaskConfirmation?
    @State private var isLoadingOlderEvents = false

    init(task: HermesRequest) {
        self.requestID = task.id
        self.initialRequest = task
    }

    init(requestID: String, initialRequest: HermesRequest?) {
        self.requestID = requestID
        self.initialRequest = initialRequest
    }

    private var task: HermesRequest? {
        state.taskDetailStates[requestID]?.request ?? initialRequest
    }

    private var detailState: NativeTaskDetailState? {
        state.taskDetailStates[requestID]
    }

    var body: some View {
        List {
            if let task {
                Section("Request") {
                    FeedStatusView(feed: detailState?.detailFeed ?? NativeFeedState(status: .offline, fetchedAt: nil, error: nil))
                    LabeledContent("Status", value: task.status.label)
                    LabeledContent("Assignee", value: NativeHumanCopy.assigneeDisplayName(task.assignee))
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
                    if let error = detailState?.detailFeed.error {
                        Text("We couldn't load this request: \(error)")
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                    if let detail = detailState?.detail {
                        ForEach(detail.taskFields) { field in
                            LabeledContent(field.label, value: field.value)
                        }
                        if let result = detail.result {
                            LabeledContent("Result", value: result)
                        }
                        if let failure = detail.failureInfo {
                            LabeledContent("Failure", value: failure)
                                .foregroundStyle(.red)
                        }
                        if let reason = detail.blockReason {
                            LabeledContent("Block reason", value: reason)
                        }
                        if !detail.parents.isEmpty {
                            VStack(alignment: .leading, spacing: 5) {
                                Text("Parent tasks")
                                    .font(.caption.bold())
                                ForEach(detail.parents, id: \.self) { relatedID in
                                    relatedTaskLink(relatedID)
                                }
                            }
                        }
                        if !detail.children.isEmpty {
                            VStack(alignment: .leading, spacing: 5) {
                                Text("Child tasks")
                                    .font(.caption.bold())
                                ForEach(detail.children, id: \.self) { relatedID in
                                    relatedTaskLink(relatedID)
                                }
                            }
                        }
                    }
                }

                if let focusRecord = state.focusRecord(for: .task(requestID)) {
                    Section("Frequently opened") {
                        Text("Opened \(focusRecord.count) \(focusRecord.count == 1 ? "time" : "times") in this app on this device.")
                        LabeledContent(
                            "Last focused",
                            value: HumanTimeFormatter.label(focusRecord.lastFocusedAt))
                    }
                }

                runsSection
                commentsSection
                if state.source == .demo || state.capabilities.execution.events {
                    eventsSection
                } else {
                    Section("Event timeline") {
                        FeedStatusView(feed: detailState?.eventsFeed ?? NativeFeedState(status: .capabilityOff, fetchedAt: nil, error: nil))
                        Text("Recent activity isn't turned on for this environment.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                if state.source == .demo || state.capabilities.outputs.list {
                    outputsSection
                } else {
                    Section("Outputs") {
                        FeedStatusView(feed: detailState?.outputsFeed ?? NativeFeedState(status: .capabilityOff, fetchedAt: nil, error: nil))
                        Text("The output list isn't turned on for this environment.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                actionsSection(task: task)
            } else {
                Section("Request") {
                    if detailState?.isLoading ?? true {
                        ProgressView("Loading request…")
                    } else {
                        FeedStatusView(feed: detailState?.detailFeed ?? NativeFeedState(status: .offline, fetchedAt: nil, error: nil))
                        if let error = detailState?.detailFeed.error {
                            Text("We couldn't load this request: \(error)")
                                .foregroundStyle(Color.red)
                        } else {
                            Text("We couldn't find this request.")
                                .foregroundStyle(Color.secondary)
                        }
                        if let initialRequest {
                            Text("Cached board title: \(initialRequest.title)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }

            if let writeError = state.writeError {
                Section("Action didn't go through") {
                    Text("We couldn't complete that action: \(writeError)")
                        .font(.callout)
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                }
            }
            if let writeNotice = state.writeNotice {
                Section("Result from the bridge") {
                    Text(writeNotice)
                        .font(.callout)
                        .foregroundStyle(.green)
                }
            }
        }
        .navigationTitle(task?.title ?? "Request")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await state.loadTaskDetail(requestID: requestID, initialRequest: initialRequest)
            if task != nil {
                state.recordFrequentlyOpenedFocus(.task(requestID))
            }
        }
        .onChange(of: state.source) { _, _ in
            Task { await state.loadTaskDetail(requestID: requestID, initialRequest: initialRequest) }
        }
        .onChange(of: state.capabilities.outputs.list) { _, enabled in
            if enabled { Task { await state.loadTaskDetail(requestID: requestID, initialRequest: initialRequest) } }
        }
        .onChange(of: state.capabilities.execution.events) { _, _ in
            Task { await state.loadTaskDetail(requestID: requestID, initialRequest: initialRequest) }
        }
        .sheet(item: $writeForm) { form in
            TaskWriteFormView(form: form)
                .environmentObject(state)
        }
        .confirmationDialog(
            pendingConfirmation?.action.prompt(
                taskTitle: task?.title ?? requestID,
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
    private var runsSection: some View {
        Section("Runs") {
            FeedStatusView(feed: detailState?.runsFeed ?? NativeFeedState(status: .offline, fetchedAt: nil, error: nil))
            if let error = detailState?.runsFeed.error {
                Text("We couldn't load runs: \(error)").font(.caption).foregroundStyle(.red)
            }
            if detailState?.runs.isEmpty ?? true {
                Text(detailState?.isLoading == true ? "Loading runs…" : "No runs yet.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            ForEach(detailState?.runs ?? []) { run in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(run.status.label)
                            .font(.caption.bold())
                        Spacer()
                        Text(run.startedAt)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    if let profile = run.profile {
                        Text("Agent: \(profile)").font(.caption)
                    }
                    if let summary = run.summary {
                        Text(summary).font(.caption)
                    }
                    if let error = run.error {
                        Text("Run details: \(error)").font(.caption).foregroundStyle(.red)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var commentsSection: some View {
        Section("Comments") {
            FeedStatusView(feed: detailState?.commentsFeed ?? NativeFeedState(status: .offline, fetchedAt: nil, error: nil))
            if let error = detailState?.commentsFeed.error {
                Text("We couldn't load comments: \(error)").font(.caption).foregroundStyle(.red)
            }
            if detailState?.comments.isEmpty ?? true {
                Text(detailState?.isLoading == true ? "Loading comments…" : "No comments yet.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            ForEach(detailState?.comments ?? []) { comment in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(comment.author).font(.caption.bold())
                        Spacer()
                        Text(comment.createdAt).font(.caption2).foregroundStyle(.secondary)
                    }
                    Text(comment.body)
                        .font(.callout)
                        .textSelection(.enabled)
                }
            }
        }
    }

    @ViewBuilder
    private var eventsSection: some View {
        Section("Event timeline") {
            FeedStatusView(feed: detailState?.eventsFeed ?? NativeFeedState(status: .offline, fetchedAt: nil, error: nil))
            if let error = detailState?.eventsFeed.error {
                Text("We couldn't load task activity: \(error)").font(.caption).foregroundStyle(.red)
            }
            if detailState?.events.isEmpty ?? true {
                Text(detailState?.isLoading == true ? "Loading activity…" : "No task activity has been recorded.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            ForEach(detailState?.events ?? []) { event in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(event.type.replacingOccurrences(of: "_", with: " ").capitalized)
                            .font(.caption.bold())
                        Spacer()
                        Text(event.createdAt).font(.caption2).foregroundStyle(.secondary)
                    }
                    Text("\(event.actor) · \(event.message)")
                        .font(.caption)
                        .textSelection(.enabled)
                }
            }
            if detailState?.nextBefore != nil {
                Button {
                    isLoadingOlderEvents = true
                    Task {
                        await state.loadMoreTaskEvents(requestID: requestID)
                        isLoadingOlderEvents = false
                    }
                } label: {
                    if isLoadingOlderEvents {
                        ProgressView().frame(maxWidth: .infinity)
                    } else {
                        Text("Load older events").frame(maxWidth: .infinity)
                    }
                }
                .disabled(isLoadingOlderEvents)
            }
        }
    }

    @ViewBuilder
    private var outputsSection: some View {
        Section("Outputs") {
            FeedStatusView(feed: detailState?.outputsFeed ?? NativeFeedState(status: .offline, fetchedAt: nil, error: nil))
            if let error = detailState?.outputsFeed.error {
                Text("We couldn't load outputs: \(error)").font(.caption).foregroundStyle(.red)
            }
            if detailState?.outputs.isEmpty ?? true {
                Text(detailState?.isLoading == true ? "Loading outputs…" : "No outputs have been saved for this task.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            ForEach(detailState?.outputs ?? []) { output in
                OutputCard(output: output)
            }
        }
    }

    @ViewBuilder
    private func actionsSection(task: HermesRequest) -> some View {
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
                    directActionButton(.withdraw, task: task)
                }
                if task.status == .running && state.capabilities.execution.stop {
                    directActionButton(.stop, task: task)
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
        }
    }

    @ViewBuilder
    private func relatedTaskLink(_ relatedID: String) -> some View {
        let relatedTask = state.requests.first { $0.id == relatedID }
        NavigationLink {
            RequestDetailView(requestID: relatedID, initialRequest: relatedTask)
        } label: {
            Text(relatedTask?.title ?? relatedID)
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

    private func directActionButton(_ action: NativeTaskConfirmationAction, task: HermesRequest) -> some View {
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

private extension HermesRunStatus {
    var label: String {
        switch self {
        case .queued: "Queued"
        case .running: "Running"
        case .succeeded: "Succeeded"
        case .failed: "Failed"
        case .cancelled: "Cancelled"
        case .unknown: "Unknown"
        }
    }
}
