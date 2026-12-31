import SwiftUI

/// The one page of a task, wherever it was opened from: who has it, what they
/// need from you, where the time went, what came out of it and what happened.
struct RequestDetailView: View {
    @EnvironmentObject private var state: AppState

    let requestID: String
    let initialRequest: HermesRequest?

    @State private var writeForm: NativeWriteForm?
    @State private var answerRequest: TaskAnswerRequest?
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

    private var detailState: NativeTaskDetailState? {
        state.taskDetailStates[requestID]
    }

    private var task: HermesRequest? {
        detailState?.request ?? initialRequest
    }

    var body: some View {
        ControlRoomPage {
            if let task {
                page(task)
            } else {
                missingTask
            }
        }
        .navigationTitle("Task")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let task {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    ShareLink(item: shareText(task)) {
                        Label("Share this task", systemImage: "square.and.arrow.up")
                            .labelStyle(.iconOnly)
                    }
                    moreMenu(task)
                }
            }
        }
        .refreshable { await load(force: true) }
        .task {
            await load()
            if task != nil {
                state.recordFrequentlyOpenedFocus(.task(requestID))
            }
        }
        .onChange(of: state.source) { _, _ in
            Task { await load() }
        }
        .onChange(of: state.capabilities.outputs.list) { _, enabled in
            if enabled { Task { await load() } }
        }
        .onChange(of: state.capabilities.execution.events) { _, _ in
            Task { await load() }
        }
        .sheet(item: $writeForm) { form in
            TaskWriteFormView(form: form)
                .environmentObject(state)
        }
        .sheet(item: $answerRequest) { request in
            TaskAnswerSheet(request: request)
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

    // MARK: The page

    @ViewBuilder
    private func page(_ task: HermesRequest) -> some View {
        let waiting = state.waitingTask(for: task)
        Text(task.title)
            .font(.title.weight(.heavy))
            .foregroundStyle(ControlRoomColor.ink)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 6)
            .accessibilityAddTraits(.isHeader)
        if let notice = state.writeNotice {
            PageNotice(text: notice)
        }
        if let error = state.writeError, answerRequest == nil {
            PageNotice(text: error, isProblem: true)
        }
        agentPanel(task, waiting: waiting)
        timeSection(task, waiting: waiting)
        resultSection
        documentsSection
        notesSection
        historySection
        PageSection("Instructions") {
            PanelText(
                task.body.isEmpty ? "The board has only the title for this task." : task.body,
                isQuiet: task.body.isEmpty)
        }
        detailsSection(task)
    }

    private func agentPanel(_ task: HermesRequest, waiting: WaitingTask?) -> some View {
        let profile = AgentRoster.profile(callsign: AgentRoster.canonicalAssignee(task.assignee))
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 12) {
                RobotView(
                    look: AgentRoster.look(forAssignee: task.assignee),
                    mood: waiting?.kind == .review ? .looking : task.status.robotMood,
                    cell: 2.5)
                VStack(alignment: .leading, spacing: 2) {
                    WorkTag(
                        waiting?.tag() ?? task.status.label,
                        tone: waiting?.kind.tone ?? task.status.tone)
                    Text(task.isUnassigned
                         ? "No agent yet"
                         : NativeHumanCopy.assigneeDisplayName(task.assignee))
                        .font(.title3.bold())
                        .foregroundStyle(ControlRoomColor.ink)
                    Text(profile?.job ?? "Added \(HumanTimeFormatter.label(task.createdAt))")
                        .font(.footnote)
                        .foregroundStyle(ControlRoomColor.secondaryInk)
                }
                Spacer(minLength: 0)
            }
            .padding(12)
            .accessibilityElement(children: .combine)
            if let waiting {
                PanelDivider()
                question(waiting)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .controlRoomPanel()
    }

    private func question(_ waiting: WaitingTask) -> some View {
        let name = waiting.task.isUnassigned
            ? "The agent"
            : NativeHumanCopy.assigneeDisplayName(waiting.task.assignee)
        return VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(waiting.kind == .review ? "\(name) asks you" : "Why it’s stuck")
                    .font(.footnote.bold())
                    .foregroundStyle(ControlRoomColor.secondaryInk)
                Text(waiting.words ?? waiting.line)
                    .font(.body)
                    .foregroundStyle(ControlRoomColor.ink)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            PanelButtonRow {
                ForEach(TaskAnswerKind.choices(for: waiting)) { kind in
                    Button(kind.label) {
                        state.clearWriteFeedback()
                        answerRequest = TaskAnswerRequest(kind: kind, task: waiting.task)
                    }
                    .buttonStyle(PanelButtonStyle(isMain: kind == .approve || kind == .reply))
                }
                Button("Add a note") { open(.comment, task: waiting.task) }
                    .buttonStyle(PanelButtonStyle())
                    .disabled(!state.canWrite(.comment))
            }
            Text(freshness)
                .font(.footnote)
                .foregroundStyle(ControlRoomColor.secondaryInk)
        }
        .padding(14)
    }

    private var freshness: String {
        if state.source == .demo { return "This is the demo, so nothing is sent." }
        if detailState?.isLoading == true { return "Checking for the latest version…" }
        if detailState?.detailFeed.status == .live {
            let checked = HumanTimeFormatter.label(detailState?.detailFeed.fetchedAt)
            return "Checked \(checked). This is the latest version."
        }
        return "This is a saved copy. Answers wait until the board is back."
    }

    @ViewBuilder
    private func timeSection(_ task: HermesRequest, waiting: WaitingTask?) -> some View {
        PageSection("Time") {
            if let time = TaskTimeModel.derive(
                task: task,
                waiting: waiting,
                time: state.taskTime(for: requestID),
                runs: detailState?.runs ?? []) {
                TaskTimeScreen(model: time)
            } else {
                PanelText("The board has no times for this task yet.", isQuiet: true)
            }
        }
    }

    @ViewBuilder
    private var resultSection: some View {
        let result = AgentWords.clean(detailState?.detail?.result)
            ?? (task?.status == .running
                ? nil
                : AgentWords.clean(detailState?.runs.compactMap(\.summary).first))
        if let result {
            PageSection("What came out of it") { PanelText(result) }
        }
        if let failure = AgentWords.clean(detailState?.detail?.failureInfo) {
            PageSection("What went wrong") { PanelText(failure) }
        }
    }

    @ViewBuilder
    private var documentsSection: some View {
        let outputs = detailState?.outputs ?? []
        PageSection("Documents", note: outputs.isEmpty ? nil : "\(outputs.count)") {
            if !outputs.isEmpty {
                PanelRows(outputs.map { output in
                    DocumentRow(
                        output: output,
                        task: task,
                        terms: state.outputTextSummary(taskID: output.taskId, outputID: output.id))
                }) { DocumentRowLink(row: $0, showsTask: false) }
            } else if detailState?.isLoading == true {
                PanelText("Looking for documents…", isQuiet: true)
            } else if state.source != .demo && !state.capabilities.outputs.list {
                PanelText("Turn on controls in Settings to see documents for this connection.", isQuiet: true)
            } else {
                PanelText("No document has been saved for this task.", isQuiet: true)
            }
        }
    }

    @ViewBuilder
    private var notesSection: some View {
        let comments = detailState?.comments ?? []
        if !comments.isEmpty {
            PageSection("Notes", note: "\(comments.count)") {
                PanelRows(comments) { comment in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(NativeHumanCopy.assigneeDisplayName(comment.author))
                                .font(.footnote.bold())
                                .foregroundStyle(ControlRoomColor.ink)
                            Spacer(minLength: 8)
                            Text(HumanTimeFormatter.label(comment.createdAt))
                                .font(.footnote)
                                .foregroundStyle(ControlRoomColor.secondaryInk)
                        }
                        Text(comment.body)
                            .font(.body)
                            .foregroundStyle(ControlRoomColor.ink)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(14)
                }
            }
        }
    }

    @ViewBuilder
    private var historySection: some View {
        let happenings = TaskHappening.list(detailState?.events ?? [])
        PageSection("What happened") {
            if happenings.isEmpty {
                PanelText(
                    detailState?.isLoading == true
                        ? "Loading…"
                        : "The board has no history for this task yet.",
                    isQuiet: true)
            } else {
                PanelRows(happenings) { happening in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Rectangle()
                            .fill(happening.tone.workTone.color)
                            .frame(width: 9, height: 9)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(happening.title)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(ControlRoomColor.ink)
                            if let words = happening.words {
                                Text(words)
                                    .font(.footnote)
                                    .foregroundStyle(ControlRoomColor.secondaryInk)
                                    .lineLimit(4)
                            }
                        }
                        Spacer(minLength: 8)
                        Text(Self.time(happening.createdAt))
                            .font(.footnote)
                            .foregroundStyle(ControlRoomColor.secondaryInk)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .accessibilityElement(children: .combine)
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
                    Text(isLoadingOlderEvents ? "Loading…" : "Show what happened before")
                }
                .buttonStyle(PanelButtonStyle())
                .disabled(isLoadingOlderEvents)
            }
        }
    }

    @ViewBuilder
    private func detailsSection(_ task: HermesRequest) -> some View {
        let detail = detailState?.detail
        let related = (detail?.parents ?? []) + (detail?.children ?? [])
        if !related.isEmpty {
            PageSection("Belongs with") {
                PanelRows(related.map(RelatedTask.init)) { item in
                    let other = state.requests.first { $0.id == item.id }
                    NavigationLink {
                        RequestDetailView(requestID: item.id, initialRequest: other)
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(other?.title ?? "A task that is no longer on the board")
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(ControlRoomColor.ink)
                                Text(detail?.parents.contains(item.id) == true
                                     ? "Comes before this one"
                                     : "Comes after this one")
                                    .font(.footnote)
                                    .foregroundStyle(ControlRoomColor.secondaryInk)
                            }
                            .multilineTextAlignment(.leading)
                            Spacer(minLength: 8)
                            PanelChevron()
                        }
                        .padding(14)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        PageSection("Details") {
            VStack(alignment: .leading, spacing: 0) {
                fact("Added", Self.time(task.createdAt))
                if task.tenant != "default" {
                    PanelDivider()
                    fact("Workspace", task.tenant)
                }
                ForEach(detail?.taskFields ?? []) { field in
                    PanelDivider()
                    fact(field.label, field.value)
                }
                if let runs = detail?.runCount, runs > 0 {
                    PanelDivider()
                    fact("Times it was worked on", "\(runs)")
                }
                if let error = detailState?.detailFeed.error {
                    PanelDivider()
                    NativeErrorDisclosure(summary: "Couldn’t load the latest details.", details: error)
                        .padding(14)
                }
            }
            .controlRoomPanel()
        }
    }

    private func fact(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label)
                .foregroundStyle(ControlRoomColor.ink)
            Spacer(minLength: 12)
            Text(value)
                .foregroundStyle(ControlRoomColor.secondaryInk)
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
        }
        .font(.subheadline)
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .accessibilityElement(children: .combine)
    }

    private var missingTask: some View {
        VStack(alignment: .leading, spacing: 10) {
            if detailState?.isLoading ?? true {
                PanelText("Loading the task…", isQuiet: true)
            } else if let error = detailState?.detailFeed.error {
                NativeErrorDisclosure(summary: "Couldn’t load this task.", details: error)
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .controlRoomPanel()
            } else {
                PanelText("This task is no longer on the board.", isQuiet: true)
            }
        }
    }

    // MARK: More actions

    private func moreMenu(_ task: HermesRequest) -> some View {
        Menu {
            Button {
                open(.comment, task: task)
            } label: {
                Label("Add a note", systemImage: "text.bubble")
            }
            .disabled(!state.canWrite(.comment))
            if task.status != .running, task.status != .done, task.status != .archived {
                Button {
                    state.clearWriteFeedback()
                    answerRequest = TaskAnswerRequest(kind: .giveToAnother, task: task)
                } label: {
                    Label("Give to another agent", systemImage: "arrow.left.arrow.right")
                }
            }
            if task.status != .blocked, task.status != .done, task.status != .archived {
                Button {
                    open(.hold, task: task)
                } label: {
                    Label("Hold this task", systemImage: "pause.circle")
                }
                .disabled(!state.canWrite(.hold))
            }
            if task.status == .running {
                confirmButton(.stop, task: task, symbol: "stop.circle")
            }
            if task.status != .archived {
                confirmButton(.withdraw, task: task, symbol: "archivebox")
            }
            if !state.canWrite(.comment) {
                Text(state.writeReadinessMessage)
            }
        } label: {
            Label("More", systemImage: "ellipsis")
                .labelStyle(.iconOnly)
        }
    }

    private func confirmButton(
        _ action: NativeTaskConfirmationAction,
        task: HermesRequest,
        symbol: String
    ) -> some View {
        Button(role: .destructive) {
            guard state.canWrite(action.writeAction), let environment = state.activeEnvironment else { return }
            state.clearWriteFeedback()
            pendingConfirmation = NativeTaskConfirmation(
                action: action,
                task: task,
                environmentID: environment.id,
                environmentName: environment.name)
        } label: {
            Label(action.label, systemImage: symbol)
        }
        .disabled(!state.canWrite(action.writeAction))
    }

    private func open(_ kind: NativeWriteFormKind, task: HermesRequest) {
        guard state.canWrite(kind.action), let environment = state.activeEnvironment else { return }
        state.clearWriteFeedback()
        writeForm = NativeWriteForm(
            kind: kind,
            task: task,
            environmentID: environment.id,
            environmentName: environment.name)
    }

    private func perform(_ confirmation: NativeTaskConfirmation) async {
        switch confirmation.action {
        case .withdraw:
            await state.withdrawTask(taskID: confirmation.task.id, environmentID: confirmation.environmentID)
        case .stop:
            await state.stopTask(taskID: confirmation.task.id, environmentID: confirmation.environmentID)
        }
        await state.reloadAfterAnswer(taskID: requestID)
    }

    private func load(force: Bool = false) async {
        await state.loadTaskDetail(requestID: requestID, initialRequest: initialRequest)
        await state.loadPressure(force: force)
    }

    private func shareText(_ task: HermesRequest) -> String {
        let waiting = state.waitingTask(for: task)
        return [
            task.title,
            "\(NativeHumanCopy.assigneeDisplayName(task.assignee)), \((waiting?.tag() ?? task.status.label).lowercased())",
        ].joined(separator: "\n")
    }

    private static func time(_ raw: String) -> String {
        guard let date = HumanTimeFormatter.date(from: raw) else { return "Time not reported" }
        return HumanTimeFormatter.moment(date)
    }
}

private struct RelatedTask: Identifiable {
    let id: String
}

/// Where the time went, on the dark screen: one bar and a line for each part.
struct TaskTimeScreen: View {
    let model: TaskTimeModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            GeometryReader { proxy in
                HStack(spacing: 0) {
                    ForEach(model.segments) { segment in
                        Rectangle()
                            .fill(segment.part.tone.screenColor)
                            .frame(width: max(3, proxy.size.width * CGFloat(segment.seconds / max(model.total, 1))))
                    }
                }
                .frame(width: proxy.size.width, alignment: .leading)
                .clipped()
            }
            .frame(height: 16)
            .accessibilityHidden(true)
            ForEach(model.segments) { segment in
                HStack(spacing: 8) {
                    Rectangle()
                        .fill(segment.part.tone.screenColor)
                        .frame(width: 9, height: 9)
                        .accessibilityHidden(true)
                    Text(segment.part.label)
                    Spacer(minLength: 8)
                    Text(NativeDurationFormatter.short(segment.seconds))
                        .monospacedDigit()
                }
                .font(.footnote.weight(.semibold))
                .foregroundStyle(ControlRoomColor.screenText)
                .accessibilityElement(children: .combine)
            }
        }
        .padding(18)
        .controlRoomScreen()
    }
}
