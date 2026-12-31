import SwiftUI

/// The work board: what needs you first, then what is being worked on, what
/// comes next and what got finished. Waiting tasks are answered right here.
struct BoardView: View {
    @EnvironmentObject private var state: AppState
    @State private var writeForm: NativeWriteForm?
    @State private var answerRequest: TaskAnswerRequest?
    @State private var chip = BoardChip.all
    @State private var query = ""
    @State private var showsAllFinished = false
    @State private var isShowingOverview = false

    /// How many finished tasks show before "Show the others".
    private static let shownFinished = 3

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        let model = state.boardPageModel()
        NavigationStack {
            ControlRoomPage {
                VStack(alignment: .leading, spacing: 12) {
                    PageSearchField(prompt: "Search the board", text: $query)
                    if trimmedQuery.isEmpty {
                        FilterChips(
                            choices: BoardChip.allCases.map { FilterChoice(value: $0, label: $0.label) },
                            selection: $chip)
                    }
                }
                if let notice = state.writeNotice {
                    PageNotice(text: notice)
                }
                if trimmedQuery.isEmpty {
                    sections(model)
                } else {
                    results(model)
                }
            }
            .navigationTitle("Work board")
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        startNewTask()
                    } label: {
                        Label("Hand over a task", systemImage: "plus")
                            .labelStyle(.iconOnly)
                    }
                    .disabled(!state.canWrite(.create))
                    Menu {
                        Button {
                            isShowingOverview = true
                        } label: {
                            Label("Overview", systemImage: "chart.bar")
                        }
                        ShareLink(item: shareSummary()) {
                            Label("Share a summary", systemImage: "square.and.arrow.up")
                        }
                    } label: {
                        Label("More", systemImage: "ellipsis")
                            .labelStyle(.iconOnly)
                    }
                }
            }
            .navigationDestination(isPresented: $isShowingOverview) { InsightsView() }
            .refreshable {
                await state.refresh()
                await state.loadBoardPage(force: true)
            }
            .task(id: state.source) { await state.loadBoardPage() }
            .onChange(of: state.requests) { _, _ in
                Task { await state.loadBoardPage(force: true) }
            }
            .onChange(of: state.capabilities.execution.events) { _, _ in
                Task { await state.loadBoardPage() }
            }
            .sheet(item: $writeForm) { form in
                TaskWriteFormView(form: form)
                    .environmentObject(state)
            }
            .sheet(item: $answerRequest) { request in
                TaskAnswerSheet(request: request)
                    .environmentObject(state)
            }
        }
    }

    // MARK: Sections

    @ViewBuilder
    private func sections(_ model: BoardPageModel) -> some View {
        let needsYou = chip == .stuck ? model.needsYou.filter { $0.kind == .stuck } : model.needsYou
        if model.isEmpty {
            emptyBoard
        } else {
            PageSection(chip == .stuck ? "Stuck" : "Needs you", note: Self.tasks(needsYou.count)) {
                if needsYou.isEmpty {
                    PanelText(
                        chip == .stuck
                            ? "Nothing is stuck."
                            : "Nothing is waiting for you.",
                        isQuiet: true)
                } else {
                    PanelRows(needsYou) { waitingRow($0) }
                }
            }
            if chip == .all || chip == .today {
                PageSection("Working", note: Self.tasks(model.working.count)) {
                    if model.working.isEmpty {
                        PanelText("No agent is working on a task right now.", isQuiet: true)
                    } else {
                        PanelRows(model.working) { lineLink($0) }
                    }
                }
                if chip == .all, !model.nextUp.isEmpty {
                    PageSection("Next up", note: Self.tasks(model.nextUp.count)) {
                        PanelRows(model.nextUp) { lineLink($0) }
                    }
                }
                finishedToday(model)
                if chip == .all { earlier(model) }
            }
        }
    }

    private func finishedToday(_ model: BoardPageModel) -> some View {
        PageSection("Finished today", note: Self.tasks(model.finishedToday.count)) {
            if model.finishedToday.isEmpty {
                PanelText("Nothing has been finished yet today.", isQuiet: true)
            } else {
                let hidden = model.finishedToday.count - Self.shownFinished
                let shown = showsAllFinished
                    ? model.finishedToday
                    : Array(model.finishedToday.prefix(Self.shownFinished))
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(shown) { line in
                        if line.id != shown.first?.id { PanelDivider() }
                        lineLink(line)
                    }
                    if hidden > 0 {
                        PanelDivider()
                        Button {
                            showsAllFinished.toggle()
                        } label: {
                            Text(showsAllFinished ? "Show fewer" : "Show the other \(hidden)")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(ControlRoomColor.accent)
                                .padding(14)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .controlRoomPanel()
            }
        }
    }

    @ViewBuilder
    private func earlier(_ model: BoardPageModel) -> some View {
        if !model.finishedEarlier.isEmpty || !model.putAway.isEmpty {
            PageSection("Before today") {
                VStack(alignment: .leading, spacing: 0) {
                    if !model.finishedEarlier.isEmpty {
                        listLink("Finished earlier", lines: model.finishedEarlier)
                    }
                    if !model.finishedEarlier.isEmpty, !model.putAway.isEmpty { PanelDivider() }
                    if !model.putAway.isEmpty {
                        listLink("Put away", lines: model.putAway)
                    }
                }
                .controlRoomPanel()
            }
        }
    }

    private var emptyBoard: some View {
        PanelText(
            state.connection == .offline
                ? "Couldn’t reach your computer, and no board has been saved on this device yet. It comes back by itself once the computer answers."
                : "There is nothing on the board yet. Use the plus at the top to hand over your first task.",
            isQuiet: true)
    }

    @ViewBuilder
    private func results(_ model: BoardPageModel) -> some View {
        let found = NativeBoardSearch.filter(
            state.requests, using: BoardTaskFilters(query: trimmedQuery))
        PageSection("Found", note: Self.tasks(found.count)) {
            if found.isEmpty {
                PanelText("No task has “\(trimmedQuery)” in its title or its agent’s name.", isQuiet: true)
            } else {
                PanelRows(found) { task in
                    NavigationLink {
                        RequestDetailView(task: task)
                    } label: {
                        TaskRow(task: task, words: model.words(for: task))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: Rows

    private func waitingRow(_ waiting: WaitingTask) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            NavigationLink {
                RequestDetailView(task: waiting.task)
            } label: {
                TaskRow(
                    task: waiting.task,
                    tag: waiting.tag(),
                    tone: waiting.kind.tone,
                    words: waiting.line)
            }
            .buttonStyle(.plain)
            PanelButtonRow {
                ForEach(TaskAnswerKind.choices(for: waiting)) { kind in
                    Button(kind.label) {
                        state.clearWriteFeedback()
                        answerRequest = TaskAnswerRequest(kind: kind, task: waiting.task)
                    }
                    .buttonStyle(PanelButtonStyle(isMain: kind == .approve || kind == .reply))
                    .accessibilityLabel("\(kind.label), \(waiting.task.title)")
                }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 12)
        }
    }

    private func lineLink(_ line: BoardLine) -> some View {
        NavigationLink {
            RequestDetailView(task: line.task)
        } label: {
            TaskRow(task: line.task, tag: line.tag, words: line.words)
        }
        .buttonStyle(.plain)
    }

    private func listLink(_ title: String, lines: [BoardLine]) -> some View {
        NavigationLink {
            BoardListPage(title: title, lines: lines)
        } label: {
            HStack {
                Text(title)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(ControlRoomColor.ink)
                Spacer(minLength: 8)
                Text(Self.tasks(lines.count))
                    .font(.subheadline)
                    .foregroundStyle(ControlRoomColor.secondaryInk)
                PanelChevron()
            }
            .padding(14)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private static func tasks(_ count: Int) -> String {
        count == 1 ? "1 task" : "\(count) tasks"
    }

    // MARK: Actions

    private func startNewTask() {
        guard state.canWrite(.create), let environment = state.activeEnvironment else { return }
        state.clearWriteFeedback()
        writeForm = NativeWriteForm(
            kind: .newRequest,
            task: nil,
            environmentID: environment.id,
            environmentName: environment.name)
    }

    private func shareSummary() -> String {
        let brief = state.boardScreenModel(filters: BoardTaskFilters()).brief
        return NativeBoardShareSummary.make(
            environmentName: state.source == .demo ? "Demo data" : state.activeEnvironmentName,
            connection: state.connection,
            eventStreamState: state.eventStreamState,
            requests: state.requests,
            events: state.boardEvents,
            eventsAvailable: brief.eventsAvailable,
            brief: brief)
    }
}

/// A plain list of tasks, for the ones the board doesn't show in full.
struct BoardListPage: View {
    let title: String
    let lines: [BoardLine]

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(lines) { line in
                    if line.id != lines.first?.id { PanelDivider() }
                    NavigationLink {
                        RequestDetailView(task: line.task)
                    } label: {
                        TaskRow(task: line.task, tag: line.tag, words: line.words)
                    }
                    .buttonStyle(.plain)
                }
            }
            .controlRoomPanel()
            .padding(14)
            .frame(maxWidth: 760)
            .frame(maxWidth: .infinity)
        }
        .background(ControlRoomColor.floor)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}
