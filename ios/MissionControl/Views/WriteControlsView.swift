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
                Section("Task") {
                    FeedStatusView(feed: detailState?.detailFeed ?? NativeFeedState(status: .offline, fetchedAt: nil, error: nil))
                    LabeledContent("Progress", value: task.status.label)
                    LabeledContent("Agent", value: NativeHumanCopy.assigneeDisplayName(task.assignee))
                    if task.tenant != "default" {
                        LabeledContent("Workspace", value: task.tenant)
                    }
                    if let error = detailState?.detailFeed.error {
                        NativeErrorDisclosure(
                            summary: "Couldn't load the task details.",
                            details: error)
                    }
                    if let detail = detailState?.detail {
                        DisclosureGroup("Details") {
                            if !task.createdAt.isEmpty {
                                LabeledContent("Added", value: HumanTimeFormatter.label(task.createdAt))
                            }
                            ForEach(detail.taskFields) { field in
                                LabeledContent(field.label, value: field.value)
                            }
                            if let result = detail.result {
                                LabeledContent("Result", value: result)
                            }
                            if let failure = detail.failureInfo {
                                LabeledContent("What went wrong", value: failure)
                                    .foregroundStyle(.red)
                            }
                            if let reason = detail.blockReason {
                                LabeledContent("Why it’s stuck", value: reason)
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
                }
                if detailState?.detail == nil, !task.createdAt.isEmpty {
                    Section("Details") {
                        LabeledContent("Added", value: HumanTimeFormatter.label(task.createdAt))
                    }
                }
                if !task.body.isEmpty {
                    Section("Task instructions") {
                        Text(task.body)
                            .textSelection(.enabled)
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
                    Section("Activity") {
                        FeedStatusView(feed: detailState?.eventsFeed ?? NativeFeedState(status: .capabilityOff, fetchedAt: nil, error: nil))
                        Text("Recent activity isn’t available for this connection.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                if state.source == .demo || state.capabilities.outputs.list {
                    outputsSection
                } else {
                    Section("Documents") {
                        FeedStatusView(feed: detailState?.outputsFeed ?? NativeFeedState(status: .capabilityOff, fetchedAt: nil, error: nil))
                        Text("The document list isn’t available for this connection.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                actionsSection(task: task)
            } else {
                Section("Task") {
                    if detailState?.isLoading ?? true {
                        ProgressView("Loading task…")
                    } else {
                        FeedStatusView(feed: detailState?.detailFeed ?? NativeFeedState(status: .offline, fetchedAt: nil, error: nil))
                        if let error = detailState?.detailFeed.error {
                            NativeErrorDisclosure(
                                summary: "Couldn't load the task details.",
                                details: error)
                        } else {
                            Text("Couldn't find this task.")
                                .foregroundStyle(Color.secondary)
                        }
                        if let initialRequest {
                            Text("Last saved title: \(initialRequest.title)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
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
                    Text(writeNotice)
                }
            }
        }
        .navigationTitle(task?.title ?? "Task")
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
                Text("This will change the work board for \(pendingConfirmation.environmentName).")
            }
        }
    }

    @ViewBuilder
    private var runsSection: some View {
        Section("Work sessions") {
            FeedStatusView(feed: detailState?.runsFeed ?? NativeFeedState(status: .offline, fetchedAt: nil, error: nil))
            if let error = detailState?.runsFeed.error {
                NativeErrorDisclosure(summary: "Couldn't load work sessions.", details: error)
            }
            if detailState?.runs.isEmpty ?? true {
                Text(detailState?.isLoading == true ? "Loading work sessions…" : "No work sessions yet.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            ForEach(detailState?.runs ?? []) { run in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(run.status.label)
                            .font(.caption.bold())
                        Spacer()
                        Text(HumanTimeFormatter.label(run.startedAt))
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
                        NativeErrorDisclosure(summary: "More information about this session.", details: error)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var commentsSection: some View {
        Section("Notes") {
            FeedStatusView(feed: detailState?.commentsFeed ?? NativeFeedState(status: .offline, fetchedAt: nil, error: nil))
            if let error = detailState?.commentsFeed.error {
                NativeErrorDisclosure(summary: "Couldn't load notes.", details: error)
            }
            if detailState?.comments.isEmpty ?? true {
                Text(detailState?.isLoading == true ? "Loading notes…" : "No notes yet.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            ForEach(detailState?.comments ?? []) { comment in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(comment.author).font(.caption.bold())
                        Spacer()
                        Text(HumanTimeFormatter.label(comment.createdAt)).font(.caption2).foregroundStyle(.secondary)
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
        Section("Recent activity") {
            FeedStatusView(feed: detailState?.eventsFeed ?? NativeFeedState(status: .offline, fetchedAt: nil, error: nil))
            if let error = detailState?.eventsFeed.error {
                NativeErrorDisclosure(summary: "Couldn't load recent activity.", details: error)
            }
            if detailState?.events.isEmpty ?? true {
                    Text(detailState?.isLoading == true ? "Loading activity…" : "No activity has been recorded for this task.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            ForEach(detailState?.events ?? []) { event in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(NativeHumanCopy.eventLabel(event.type))
                            .font(.caption.bold())
                        Spacer()
                        Text(HumanTimeFormatter.label(event.createdAt)).font(.caption2).foregroundStyle(.secondary)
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
                        Text("Show older activity").frame(maxWidth: .infinity)
                    }
                }
                .disabled(isLoadingOlderEvents)
            }
        }
    }

    @ViewBuilder
    private var outputsSection: some View {
        Section("Documents") {
            FeedStatusView(feed: detailState?.outputsFeed ?? NativeFeedState(status: .offline, fetchedAt: nil, error: nil))
            if let error = detailState?.outputsFeed.error {
                NativeErrorDisclosure(summary: "Couldn't load documents.", details: error)
            }
            if detailState?.outputs.isEmpty ?? true {
                Text(detailState?.isLoading == true ? "Loading documents…" : "No documents have been saved for this task.")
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
        case .queued: "Waiting"
        case .running: "Working"
        case .succeeded: "Finished"
        case .failed: "Failed"
        case .cancelled: "Ended"
        case .unknown: "Not reported"
        }
    }
}
