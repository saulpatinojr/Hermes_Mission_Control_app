import SwiftUI

/// A task that waits for the person, with its answers right under it. The
/// work board and the Office use the same one.
struct WaitingRow: View {
    @EnvironmentObject private var state: AppState
    let waiting: WaitingTask
    let onAnswer: (TaskAnswerRequest) -> Void

    var body: some View {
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
                        onAnswer(TaskAnswerRequest(kind: kind, task: waiting.task))
                    }
                    .buttonStyle(PanelButtonStyle(isMain: kind == .approve || kind == .reply))
                    .accessibilityLabel("\(kind.label), \(waiting.task.title)")
                }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 12)
        }
    }
}

/// A list of tasks opened from the Office. The ones that wait for the person
/// can be answered here.
struct OfficeTaskSheet: View {
    enum Content {
        /// Everything behind "2 tasks need you".
        case needsYou
        case counter(WorkloadCounter)
        case unassigned([HermesRequest])
    }

    @EnvironmentObject private var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var answerRequest: TaskAnswerRequest?
    let content: Content

    private var eventsLoaded: Bool {
        state.source != .demo
            && (state.notificationsFeed.status == .live || state.notificationsFeed.status == .cached)
    }

    private var title: String {
        switch content {
        case .needsYou: "Waiting for you"
        case .counter(let counter): counter.label
        case .unassigned: "Work without an agent"
        }
    }

    private var tasks: [HermesRequest] {
        switch content {
        case .needsYou:
            return state.boardPageModel().needsYou.map(\.task)
        case .counter(let counter):
            return NativeWorkloadSnapshot.derive(
                requests: state.requests,
                events: eventsLoaded ? state.boardEvents : [],
                eventsLoaded: eventsLoaded).counter(counter)?.tasks ?? []
        case .unassigned(let tasks):
            return tasks
        }
    }

    var body: some View {
        let board = state.boardPageModel()
        let waiting = Dictionary(
            board.needsYou.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let tasks = self.tasks
        let stopped = self.stopped(notIn: Set(tasks.map(\.id)))
        NavigationStack {
            ControlRoomPage {
                if let notice = state.writeNotice {
                    PageNotice(text: notice)
                }
                if tasks.isEmpty && stopped.isEmpty {
                    PanelText("No task is in this group right now.", isQuiet: true)
                }
                if !tasks.isEmpty {
                    PanelRows(tasks) { task in
                        if let waiting = waiting[task.id] {
                            WaitingRow(waiting: waiting) { answerRequest = $0 }
                        } else {
                            row(task, words: board.words(for: task))
                        }
                    }
                }
                if !stopped.isEmpty {
                    PageSection("Stopped unexpectedly", note: "\(stopped.count)") {
                        PanelRows(stopped) { item in
                            row(
                                item.task,
                                words: item.reason ?? "The board doesn’t say why.",
                                tag: "Stopped",
                                tone: .stuck)
                        }
                    }
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .sheet(item: $answerRequest) { request in
                TaskAnswerSheet(request: request)
                    .environmentObject(state)
            }
        }
    }

    /// Work that broke off and isn't running again belongs to "needs you".
    private func stopped(notIn known: Set<String>) -> [DraftingFloorTriageItem] {
        guard case .needsYou = content else { return [] }
        return DraftingFloorTriage.derive(
            requests: state.requests,
            events: eventsLoaded ? state.boardEvents : [],
            eventsLoaded: eventsLoaded,
            taskDetails: state.taskDetailStates.compactMapValues(\.detail)).items
            .filter { $0.kind == .stoppedUnexpectedly && !known.contains($0.id) }
    }

    private func row(
        _ task: HermesRequest,
        words: String,
        tag: String? = nil,
        tone: WorkTone? = nil
    ) -> some View {
        NavigationLink {
            RequestDetailView(task: task)
        } label: {
            TaskRow(task: task, tag: tag, tone: tone, words: words)
        }
        .buttonStyle(.plain)
    }
}
