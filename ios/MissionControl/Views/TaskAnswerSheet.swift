import SwiftUI

enum TaskAnswerKind: String, Identifiable {
    case approve
    case sendBack
    case reply
    case giveToAnother

    var id: String { rawValue }

    static func choices(for waiting: WaitingTask) -> [TaskAnswerKind] {
        waiting.kind == .review ? [.approve, .sendBack] : [.reply, .giveToAnother]
    }

    var label: String {
        switch self {
        case .approve: "Approve"
        case .sendBack: "Send back"
        case .reply: "Answer"
        case .giveToAnother: "Give to another"
        }
    }

    fileprivate var title: String {
        switch self {
        case .approve: "Approve this?"
        case .sendBack: "What should change?"
        case .reply: "Your answer"
        case .giveToAnother: "Who should do it?"
        }
    }

    fileprivate var prompt: String {
        switch self {
        case .approve, .giveToAnother: "Add a note, if you like"
        case .sendBack: "Say what you would like changed"
        case .reply: "Write what the agent needs to know"
        }
    }

    fileprivate var sendLabel: String {
        switch self {
        case .approve: "Approve"
        case .sendBack: "Send back"
        case .reply: "Send answer"
        case .giveToAnother: "Give it to them"
        }
    }

    fileprivate var needsWords: Bool { self == .sendBack || self == .reply }
}

struct TaskAnswerRequest: Identifiable {
    var kind: TaskAnswerKind
    var task: HermesRequest
    var id: String { "\(kind.rawValue)-\(task.id)" }
}

/// One small page to answer a waiting task: the agent's question, your words,
/// and a check that this is still the latest version.
struct TaskAnswerSheet: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.dismiss) private var dismiss

    let request: TaskAnswerRequest

    @State private var words = ""
    @State private var chosenAgent: String?
    @State private var seen: TaskSeen?
    @State private var checkedTask: HermesRequest?
    @State private var environmentID: String?
    @State private var hasSent = false

    private var kind: TaskAnswerKind { request.kind }
    private var task: HermesRequest { checkedTask ?? request.task }
    private var detailState: NativeTaskDetailState? { state.taskDetailStates[task.id] }

    private var waiting: WaitingTask? {
        state.waitingTask(for: task)
    }

    private var answer: TaskAnswer? {
        switch kind {
        case .approve: .approve(note: words)
        case .sendBack: .sendBack(reason: words)
        case .reply: .reply(words)
        case .giveToAnother: chosenAgent.map { .giveTo(agent: $0, note: words) }
        }
    }

    private var canSend: Bool {
        guard let answer, seen != nil, answer.steps(for: task.status) != nil,
              state.canAnswerReview(task) else { return false }
        return !hasSent && answer.actions(for: task.status).allSatisfy { state.canWrite($0) }
    }

    var body: some View {
        NavigationStack {
            ControlRoomPage {
                question
                if kind == .giveToAnother { agents }
                PageSection(kind == .giveToAnother ? "A note for them" : kind.title) {
                    TextField(kind.prompt, text: $words, axis: .vertical)
                        .lineLimit(3...10)
                        .padding(14)
                        .foregroundStyle(ControlRoomColor.ink)
                        .controlRoomPanel()
                }
                if let error = state.writeError {
                    PageNotice(text: error, isProblem: true)
                }
                Button {
                    Task { await send() }
                } label: {
                    if state.isWriting {
                        ProgressView()
                    } else {
                        Text(kind.sendLabel)
                    }
                }
                .buttonStyle(PanelButtonStyle(isMain: true))
                .disabled(!canSend)
                Text(status)
                    .font(.footnote)
                    .foregroundStyle(ControlRoomColor.secondaryInk)
                    .padding(.horizontal, 6)
            }
            .navigationTitle(kind.label)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                        .disabled(state.isWriting)
                }
            }
            .task { await check() }
        }
        .interactiveDismissDisabled(state.isWriting)
    }

    private var question: some View {
        HStack(alignment: .top, spacing: 12) {
            RobotView(
                look: AgentRoster.look(forAssignee: task.assignee),
                mood: waiting?.kind == .stuck ? .stuck : .looking,
                cell: 2.4)
            VStack(alignment: .leading, spacing: 4) {
                Text(task.title)
                    .font(.headline)
                    .foregroundStyle(ControlRoomColor.ink)
                Text(waiting?.line ?? "\(task.status.label), added \(HumanTimeFormatter.label(task.createdAt))")
                    .font(.body)
                    .foregroundStyle(ControlRoomColor.ink)
                    .textSelection(.enabled)
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .controlRoomPanel()
    }

    private var agents: some View {
        PageSection(kind.title) {
            AgentPicker(
                selection: $chosenAgent,
                excluding: AgentRoster.canonicalAssignee(task.assignee))
        }
    }

    /// One line that says whether sending is possible and why not.
    private var status: String {
        if state.isWriting { return "Checking the task once more, then sending." }
        if state.source == .demo { return "This is the demo, so nothing is sent." }
        if !state.canAnswerReview(task) {
            return "Your computer needs the newest version before it can take this answer. You can still add a note to the task."
        }
        if seen == nil {
            return detailState?.isLoading == true
                ? "Checking for the latest version…"
                : "Couldn’t check for the latest version, so sending waits. Pull down on the board to try again."
        }
        if let answer, !answer.actions(for: task.status).allSatisfy({ state.canWrite($0) }), !state.isRefreshing {
            return state.writeReadinessMessage
        }
        if kind.needsWords && words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "Checked just now. Write a few words, and you can send it."
        }
        if kind == .giveToAnother && chosenAgent == nil {
            return "Checked just now. Pick an agent, and you can send it."
        }
        return "Checked just now. This is still the latest version."
    }

    private func check() async {
        state.clearWriteFeedback()
        environmentID = state.activeEnvironment?.id
        await state.loadTaskDetail(requestID: request.task.id, initialRequest: request.task)
        guard let detail = detailState?.detail, let latest = detailState?.request,
              detailState?.detailFeed.status == .live || state.source == .demo else { return }
        checkedTask = latest
        seen = TaskSeen(task: latest, detail: detail)
    }

    private func send() async {
        guard let answer, let seen, let environmentID, canSend else { return }
        await state.answerTask(answer, to: task, seen: seen, environmentID: environmentID)
        if state.writeError == nil {
            hasSent = true
            dismiss()
        }
        await state.reloadAfterAnswer(taskID: task.id)
        if !hasSent { recheck() }
    }

    /// After a refusal the newest version is shown, so the next try is about
    /// what the person can see.
    private func recheck() {
        guard let detail = detailState?.detail, let latest = detailState?.request else { return }
        checkedTask = latest
        seen = TaskSeen(task: latest, detail: detail)
    }
}

/// Every agent on the roster, by its robot.
struct AgentPicker: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Binding var selection: String?
    var excluding: String?

    private var profiles: [AgentRosterProfile] {
        AgentRoster.profiles.filter { $0.callsign != excluding }
    }

    var body: some View {
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: dynamicTypeSize.isAccessibilitySize ? 150 : 82), spacing: 8)],
            spacing: 8
        ) {
            ForEach(profiles) { profile in
                let isOn = selection == profile.callsign
                Button {
                    selection = profile.callsign
                } label: {
                    VStack(spacing: 2) {
                        RobotView(look: profile.look, cell: 2, headOnly: true)
                        Text(NativeHumanCopy.agentDisplayName(profile.callsign))
                            .font(.footnote.bold())
                            .foregroundStyle(ControlRoomColor.ink)
                        Text(profile.job)
                            .font(.caption2)
                            .foregroundStyle(ControlRoomColor.secondaryInk)
                        Spacer(minLength: 0)
                    }
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 3)
                    .padding(.vertical, 9)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(isOn ? ControlRoomColor.tile : ControlRoomColor.panel)
                    .overlay {
                        Rectangle().strokeBorder(
                            isOn ? ControlRoomColor.accent : ControlRoomColor.outline,
                            lineWidth: 3)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(isOn ? [.isButton, .isSelected] : .isButton)
            }
        }
    }
}
