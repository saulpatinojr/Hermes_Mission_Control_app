import SwiftUI

struct AgentsView: View {
    @EnvironmentObject private var state: AppState
    @State private var selectedAgent: AgentRosterCard?

    private var rosterCards: [AgentRosterCard] {
        AgentRoster.makeCards(
            agents: state.agents,
            requests: state.requests,
            isDemo: state.source == .demo)
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    FeedStatusView(feed: state.agentsFeed)
                    if let error = state.agentsFeed.error {
                        Text("We couldn't load agent activity: \(error)")
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }
                if state.source == .demo {
                    Section("Demo agent examples") {
                        Text("These sample profiles are separate from the live agent roster.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Section(state.source == .demo ? "Sample profiles" : "Agent roster") {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 138), spacing: 10)], alignment: .leading, spacing: 10) {
                        ForEach(rosterCards) { card in
                            rosterCardLink(card)
                        }
                    }
                    .padding(.vertical, 4)
                }
                if state.source != .demo {
                    Section("Detailed bridge records") {
                        if state.agents.isEmpty {
                            Text(state.isLoadingAgents
                                 ? "Loading bridge agent profiles…"
                                 : "No bridge agent profiles with reported runs were returned. The roster above remains visible.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            DisclosureGroup("Show \(state.agents.count) bridge profile record\(state.agents.count == 1 ? "" : "s")") {
                                ForEach(state.agents) { agent in
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(agent.name).font(.headline)
                                        Text(agent.role).font(.subheadline)
                                        Text(agent.description)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                        HStack {
                                            if let runs = agent.runCount { Text("Runs \(runs)") }
                                            if let done = agent.doneCount { Text("Done \(done)") }
                                            if let failed = agent.failedCount { Text("Failed \(failed)") }
                                        }
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        if let requestID = agent.currentRequestId {
                                            NavigationLink {
                                                RequestDetailView(
                                                    requestID: requestID,
                                                    initialRequest: state.requests.first { $0.id == requestID })
                                            } label: {
                                                Label("Open current task", systemImage: "arrow.turn.down.right")
                                                    .font(.caption)
                                            }
                                        }
                                    }
                                    .padding(.vertical, 4)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Agents")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task { await state.loadAgents() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(state.isLoadingAgents)
                }
            }
            .task { await state.loadAgents() }
            .onChange(of: state.source) { _, _ in
                Task { await state.loadAgents() }
            }
            .refreshable { await state.loadAgents() }
            .sheet(item: $selectedAgent) { card in
                AgentRosterDetailSheet(card: card)
                .environmentObject(state)
            }
        }
    }

    @ViewBuilder
    private func rosterCardLink(_ card: AgentRosterCard) -> some View {
        Button {
            selectedAgent = card
        } label: {
            rosterCard(card)
        }
        .buttonStyle(.plain)
    }

    private func rosterCard(_ card: AgentRosterCard) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Spacer(minLength: 0)
                PixelCharacterView(look: card.look, size: CGSize(width: 62, height: 74))
                Spacer(minLength: 0)
            }
            Text(card.callsign.map(NativeHumanCopy.agentDisplayName) ?? card.displayName)
                .font(.headline)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity, alignment: .center)
            if let team = card.team {
                Text(team)
                    .font(.caption2.bold())
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
            }
            Text(card.sourceOrRole)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .center)
            HStack(spacing: 5) {
                Circle()
                    .fill(card.workState == .working ? Color.green : Color.secondary.opacity(0.65))
                    .frame(width: 7, height: 7)
                Text(card.workState.label)
                    .font(.caption2)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .center)
            if let activityNote = card.activityNote {
                Text(activityNote)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
            }
            HStack(spacing: 6) {
                if let runs = card.runCount { Text("Runs \(runs)") }
                if let done = card.doneCount { Text("Done \(done)") }
                if let failed = card.failedCount { Text("Failed \(failed)") }
            }
            .font(.system(size: 9, weight: .medium, design: .monospaced))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
        }
        .frame(maxWidth: .infinity, minHeight: 196, alignment: .top)
        .padding(9)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(Color.primary.opacity(0.035)))
        .overlay {
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(Color.primary.opacity(0.11), lineWidth: 1)
        }
        .contentShape(RoundedRectangle(cornerRadius: 10))
    }
}

private struct AgentRosterDetailSheet: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.dismiss) private var dismiss
    let card: AgentRosterCard

    private var recentWork: AgentRecentWork {
        AgentRecentWork.derive(
            profileName: card.callsign ?? card.displayName,
            requests: state.requests)
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 14) {
                        PixelCharacterView(look: card.look, size: CGSize(width: 68, height: 82))
                        VStack(alignment: .leading, spacing: 4) {
                            Text(card.callsign.map(NativeHumanCopy.agentDisplayName) ?? card.displayName)
                                .font(.title3.bold())
                            if let team = card.team { Text(team).font(.subheadline) }
                            Text(card.sourceOrRole)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                Section("Reported activity") {
                    Label(card.workState.label, systemImage: card.workState == .working ? "circle.fill" : "circle")
                    if let note = card.activityNote { Text(note) }
                    if let runs = card.runCount { LabeledContent("Runs", value: "\(runs)") }
                    if let done = card.doneCount { LabeledContent("Done", value: "\(done)") }
                    if let failed = card.failedCount { LabeledContent("Failed", value: "\(failed)") }
                    if card.runCount == nil && card.doneCount == nil && card.failedCount == nil {
                        Text("No run totals have been reported.")
                            .foregroundStyle(.secondary)
                    }
                }
                Section("Current task") {
                    if let task = task(withID: card.currentTaskID) {
                        NavigationLink {
                            RequestDetailView(task: task)
                        } label: {
                            Label(task.title, systemImage: "arrow.turn.down.right")
                        }
                    } else {
                        Text("No running task is on the board for this profile.")
                            .foregroundStyle(.secondary)
                    }
                }
                Section("Open tasks") {
                    if recentWork.openTasks.isEmpty {
                        Text("No open tasks are assigned to this profile.")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(recentWork.openTasks) { task in
                            NavigationLink {
                                RequestDetailView(task: task)
                            } label: {
                                taskRow(task)
                            }
                        }
                    }
                }
                Section("Recently finished · board snapshot") {
                    Text("These done tasks are in the current board snapshot; the dates below are creation dates, not finish times.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if recentWork.recentlyDone.isEmpty {
                        Text("No done tasks for this profile are in the board snapshot.")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(recentWork.recentlyDone) { task in
                            NavigationLink {
                                RequestDetailView(task: task)
                            } label: {
                                taskRow(task)
                            }
                        }
                    }
                }
                if card.isDemo {
                    Section {
                        Text("Demo sample profile; this is not a live agent roster entry.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle(card.callsign.map(NativeHumanCopy.agentDisplayName) ?? card.displayName)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private func task(withID id: String?) -> HermesRequest? {
        guard let id else { return nil }
        return state.requests.first { $0.id == id }
    }

    private func taskRow(_ task: HermesRequest) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(task.title)
                .foregroundStyle(.primary)
            Text("Created \(HumanTimeFormatter.label(task.createdAt))")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

struct NotificationsView: View {
    @EnvironmentObject private var state: AppState
    @State private var isShowingRecordedActivity = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack {
                        FeedStatusView(feed: state.notificationsFeed)
                        Spacer()
                        Text("\(state.notificationsUnreadCount) unread")
                            .font(.caption.bold())
                            .foregroundStyle(state.notificationsUnreadCount > 0 ? Color.accentColor : Color.secondary)
                    }
                    if let error = state.notificationsFeed.error {
                        Text("We couldn't load activity: \(error)")
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }
                if state.notifications.isEmpty {
                    Section {
                        Text(state.isLoadingNotifications
                             ? "Loading activity…"
                             : (state.notificationsFeed.status == .capabilityOff
                                ? "Recent activity isn't turned on for this environment."
                                : "No updates that need a notification are available."))
                            .foregroundStyle(.secondary)
                    }
                }
                ForEach(state.notifications) { notification in
                    Section {
                        NavigationLink {
                            let request = state.requests.first { $0.id == notification.taskId }
                            RequestDetailView(requestID: notification.taskId, initialRequest: request)
                        } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                HStack {
                                    Text(notification.displayLabel)
                                        .font(.caption.bold())
                                        .foregroundStyle(notification.notificationClass == .failed ? Color.red : Color.accentColor)
                                    Spacer()
                                    Text(HumanTimeFormatter.label(notification.createdAt))
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Text(notification.taskTitle)
                                    .font(.headline)
                                Text(NativeHumanCopy.notificationMessage(notification))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(3)
                            }
                        }
                    }
                }
                if state.notificationsNextBefore != nil {
                    Section {
                        Button {
                            Task { await state.loadMoreNotifications() }
                        } label: {
                            if state.isLoadingNotifications {
                                ProgressView()
                                    .frame(maxWidth: .infinity)
                            } else {
                                Text("Load older activity")
                                    .frame(maxWidth: .infinity)
                            }
                        }
                        .disabled(state.isLoadingNotifications)
                    }
                }
            }
            .navigationTitle("Notifications")
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if state.canOpenRecordedActivity {
                        Button {
                            isShowingRecordedActivity = true
                        } label: {
                            Image(systemName: "clock.arrow.circlepath")
                        }
                        .accessibilityLabel("Recorded activity")
                    }
                    Button {
                        Task { await state.loadBoardEvents() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(state.isLoadingNotifications)
                }
            }
            .sheet(isPresented: $isShowingRecordedActivity) {
                RecordedActivityView()
                    .environmentObject(state)
            }
            .task {
                await state.loadBoardEvents()
                state.markNotificationsRead()
            }
            .onChange(of: state.source) { _, _ in
                Task {
                    await state.loadBoardEvents()
                    state.markNotificationsRead()
                }
            }
            .onChange(of: state.capabilities.execution.events) { _, _ in
                Task {
                    await state.loadBoardEvents()
                    state.markNotificationsRead()
                }
            }
            .refreshable {
                await state.loadBoardEvents()
                state.markNotificationsRead()
            }
        }
    }
}
