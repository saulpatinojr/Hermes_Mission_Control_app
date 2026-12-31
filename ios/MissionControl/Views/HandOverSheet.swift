import SwiftUI

/// Give an agent a new task: pick who, say what, and see it arrive.
struct HandOverSheet: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var draft: HandOver
    @State private var environmentID: String?
    @State private var taskID: String?
    @State private var sentAt: Date?
    @State private var instructedAt: Date?
    @State private var startedAt: Date?

    init(agent: String? = nil) {
        _draft = State(initialValue: HandOver(agent: agent))
    }

    private var task: HermesRequest? {
        taskID.flatMap { id in state.requests.first { $0.id == id } }
    }

    private var hasSent: Bool { sentAt != nil }
    private var needsInstructions: Bool { !draft.cleanInstructions.isEmpty }
    private var isComplete: Bool { hasSent && (!needsInstructions || instructedAt != nil) }

    var body: some View {
        NavigationStack {
            ControlRoomPage {
                if !hasSent {
                    PageSection("Who should do it?") {
                        AgentPicker(selection: Binding(
                            get: { draft.agent },
                            set: { draft.agent = $0 ?? "cap" }))
                        Text("Not sure? Leave it with Cap, who gives it to the right agent.")
                            .font(.footnote)
                            .foregroundStyle(ControlRoomColor.secondaryInk)
                            .padding(.horizontal, 6)
                    }
                    PageSection("What is it?") {
                        VStack(alignment: .leading, spacing: 0) {
                            TextField("The task in a few words", text: $draft.title, axis: .vertical)
                                .font(.body.weight(.semibold))
                                .lineLimit(1...3)
                                .padding(14)
                            PanelDivider()
                            TextField(
                                "Anything \(draft.agentName) should know: the result you want, limits, where to look",
                                text: $draft.instructions,
                                axis: .vertical)
                                .lineLimit(4...12)
                                .padding(14)
                        }
                        .foregroundStyle(ControlRoomColor.ink)
                        .controlRoomPanel()
                    }
                }
                if let error = state.writeError {
                    PageNotice(text: error, isProblem: true)
                }
                if !isComplete {
                    Button {
                        Task { await send() }
                    } label: {
                        if state.isWriting {
                            ProgressView()
                        } else {
                            Text(hasSent ? "Add the instructions again" : "Send to \(draft.agentName)")
                        }
                    }
                    .buttonStyle(PanelButtonStyle(isMain: true))
                    .disabled(!draft.canSend || !state.canWrite(.create))
                    if !state.canWrite(.create), !state.isWriting, !state.isRefreshing {
                        Text(state.writeReadinessMessage)
                            .font(.footnote)
                            .foregroundStyle(ControlRoomColor.secondaryInk)
                            .padding(.horizontal, 6)
                    }
                }
                PageSection(hasSent ? draft.cleanTitle : "After you send it") { checklist }
                if let taskID, isComplete {
                    NavigationLink("Open the task") {
                        RequestDetailView(requestID: taskID, initialRequest: task)
                    }
                    .buttonStyle(PanelButtonStyle())
                }
            }
            .navigationTitle("Hand over a task")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(hasSent ? "Done" : "Close") { dismiss() }
                        .disabled(state.isWriting)
                }
            }
            .onAppear {
                guard environmentID == nil else { return }
                state.clearWriteFeedback()
                environmentID = state.activeEnvironment?.id
            }
            .onChange(of: state.requests) { _, _ in noteStart() }
            .onDisappear { state.clearWriteFeedback() }
        }
        .interactiveDismissDisabled(state.isWriting || (!draft.cleanTitle.isEmpty && !hasSent))
    }

    private var checklist: some View {
        VStack(alignment: .leading, spacing: 0) {
            step("Sent to the board", at: sentAt)
            if needsInstructions || !hasSent {
                PanelDivider()
                step("Instructions added", at: instructedAt)
            }
            PanelDivider()
            step("\(draft.agentName) picks it up", at: startedAt)
        }
        .controlRoomPanel()
    }

    private func step(_ label: String, at date: Date?) -> some View {
        HStack(spacing: 10) {
            Image(systemName: date == nil ? "square" : "checkmark.square.fill")
                .foregroundStyle(date == nil ? ControlRoomColor.secondaryInk : ControlRoomColor.working)
                .accessibilityHidden(true)
            Text(label)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(ControlRoomColor.ink)
            Spacer(minLength: 8)
            Text(date.map { HumanTimeFormatter.clock($0) } ?? "Waiting")
                .font(.footnote)
                .foregroundStyle(ControlRoomColor.secondaryInk)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .accessibilityElement(children: .combine)
    }

    private func send() async {
        guard let environmentID, draft.canSend else { return }
        if taskID == nil {
            taskID = await state.handOver(draft, environmentID: environmentID)
            guard taskID != nil else { return }
            sentAt = Date()
        }
        if let taskID, needsInstructions, instructedAt == nil {
            await state.addComment(taskID: taskID, text: draft.cleanInstructions, environmentID: environmentID)
            if state.writeError == nil { instructedAt = Date() }
        }
        noteStart()
    }

    private func noteStart() {
        if startedAt == nil, HandOver.isStarted(task) { startedAt = Date() }
    }
}
