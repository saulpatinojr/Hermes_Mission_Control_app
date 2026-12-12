import SwiftUI

struct AgentsView: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var selectedAgent: AgentRosterCard?

    private var rosterGridColumns: [GridItem] {
        if dynamicTypeSize.isAccessibilitySize {
            return [GridItem(.flexible(), alignment: .top)]
        }
        return [GridItem(.adaptive(minimum: 138), spacing: 10, alignment: .top)]
    }

    var body: some View {
        let roster = state.rosterScreenModel()
        NavigationStack {
            List {
                Section {
                    FeedStatusView(feed: state.agentsFeed)
                    if let error = state.agentsFeed.error {
                        NativeErrorDisclosure(summary: "Couldn't load the agent list.", details: error)
                    }
                }
                if state.source == .demo {
                    Section("Demo agent examples") {
                        Text("These examples are separate from the agents on your connection.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Section(state.source == .demo ? "Sample agents" : "Agent list") {
                    LazyVGrid(columns: rosterGridColumns, alignment: .leading, spacing: 10) {
                        ForEach(roster.cards) { card in
                            rosterCardLink(card)
                        }
                    }
                    .padding(.vertical, 4)
                }
                if state.source != .demo {
                    Section("Details") {
                        if state.agents.isEmpty {
                            Text(state.isLoadingAgents
                                 ? "Loading agent details…"
                                 : "No additional agent details are available. The agent list above remains visible.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            DisclosureGroup("Show details for \(state.agents.count) agent\(state.agents.count == 1 ? "" : "s")") {
                                ForEach(state.agents) { agent in
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(agent.name).font(.headline)
                                        Text(agent.role).font(.subheadline)
                                        Text(agent.description)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                        HStack {
                                            if let runs = agent.runCount { Text("Work sessions \(runs)") }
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
                                                Label("Open current work", systemImage: "arrow.turn.down.right")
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
                        Task { await state.loadAgents(force: true) }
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
            .refreshable { await state.loadAgents(force: true) }
            .sheet(item: $selectedAgent) { card in
                AgentRosterDetailSheet(
                    card: card,
                    recentWork: state.rosterScreenModel().recentWork(for: card))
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
                .nativeReservedLineLimit(1, dynamicTypeSize: dynamicTypeSize)
                .truncationMode(.tail)
                .minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity, alignment: .center)
            if let team = card.team {
                Text(team)
                    .font(.caption2.bold())
                    .foregroundStyle(.secondary)
                    .nativeReservedLineLimit(1, dynamicTypeSize: dynamicTypeSize)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .center)
            } else {
                Text("Team")
                    .font(.caption2.bold())
                    .lineLimit(1, reservesSpace: true)
                    .hidden()
                    .accessibilityHidden(true)
            }
            Text(LivingOfficeCopy.roleLabel(card.sourceOrRole))
                .font(.caption2)
                .foregroundStyle(.secondary)
                .nativeReservedLineLimit(2, dynamicTypeSize: dynamicTypeSize)
                .truncationMode(.tail)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .center)
            HStack(spacing: 5) {
                Circle()
                    .fill(
                        card.reportedState == .working
                            ? Color.green
                            : card.reportedState == .blocked
                                ? Color.orange
                                : Color.secondary.opacity(0.65))
                    .frame(width: 7, height: 7)
                Text(card.reportedStateLabel)
                    .font(.caption2)
                    .nativeReservedLineLimit(1, dynamicTypeSize: dynamicTypeSize)
                    .truncationMode(.tail)
            }
            .frame(maxWidth: .infinity, alignment: .center)
            if let recentTaskSummary = card.recentTaskSummary {
                Text(recentTaskSummary)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .nativeReservedLineLimit(2, dynamicTypeSize: dynamicTypeSize)
                    .truncationMode(.tail)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity)
            } else {
                Text("Most recent task status")
                    .font(.caption2)
                    .nativeReservedLineLimit(2, dynamicTypeSize: dynamicTypeSize)
                    .hidden()
                    .accessibilityHidden(true)
            }
            if let activityNote = card.activityNote {
                Text(activityNote)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .nativeReservedLineLimit(2, dynamicTypeSize: dynamicTypeSize)
                    .truncationMode(.tail)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
            } else {
                Text("Activity note")
                    .font(.caption2)
                    .lineLimit(2, reservesSpace: true)
                    .hidden()
                    .accessibilityHidden(true)
            }
            HStack(spacing: 6) {
                if let runs = card.runCount { Text("\(runs) sessions") }
                if let done = card.doneCount { Text("Done \(done)") }
                if let failed = card.failedCount { Text("Failed \(failed)") }
                if card.runCount == nil && card.doneCount == nil && card.failedCount == nil {
                    Text("0 sessions")
                        .hidden()
                        .accessibilityHidden(true)
                }
            }
            .font(.caption2.monospaced())
            .foregroundStyle(.secondary)
            .nativeReservedLineLimit(1, dynamicTypeSize: dynamicTypeSize)
            .truncationMode(.tail)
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
    let recentWork: AgentRecentWork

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
                            Text(LivingOfficeCopy.roleLabel(card.sourceOrRole))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    DisclosureGroup("Details") {
                        LabeledContent("Role as provided", value: card.sourceOrRole)
                    }
                }
                Section("Activity reported") {
                    Label(card.reportedStateLabel, systemImage: card.reportedState == .working ? "circle.fill" : "circle")
                    if let recentTaskSummary = card.recentTaskSummary {
                        Text(recentTaskSummary)
                    }
                    if card.reportedState == .idle, let idleSince = card.idleSince {
                        LabeledContent("Idle since", value: HumanTimeFormatter.label(idleSince))
                    }
                    if let note = card.activityNote { Text(note) }
                    if let runs = card.runCount { LabeledContent("Work sessions", value: "\(runs)") }
                    if let done = card.doneCount { LabeledContent("Done", value: "\(done)") }
                    if let failed = card.failedCount { LabeledContent("Failed", value: "\(failed)") }
                    if card.runCount == nil && card.doneCount == nil && card.failedCount == nil {
                        Text("No work totals have been reported.")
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
                        Text("No task is listed as currently being worked on for this agent.")
                            .foregroundStyle(.secondary)
                    }
                }
                Section("Unfinished tasks") {
                    if recentWork.openTasks.isEmpty {
                        Text("No unfinished tasks are assigned to this agent.")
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
                Section("Done tasks") {
                    Text("These tasks are marked done on the current board. The dates show when they were added, not when they finished.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if recentWork.recentlyDone.isEmpty {
                        Text("No tasks are marked done for this agent.")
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
                        Text("Demo agent — sample data, not connected.")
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
            Text("Added \(HumanTimeFormatter.label(task.createdAt))")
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
                        NativeErrorDisclosure(summary: "Couldn't load recent activity.", details: error)
                    }
                }
                if state.notifications.isEmpty {
                    Section {
                        Text(state.isLoadingNotifications
                             ? "Loading activity…"
                             : (state.notificationsFeed.status == .capabilityOff
                                 ? "Recent activity isn't available for this connection."
                                 : "No recent updates need your attention."))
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
            .navigationTitle("Updates")
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if state.canOpenRecordedActivity {
                        Button {
                            isShowingRecordedActivity = true
                        } label: {
                            Image(systemName: "clock.arrow.circlepath")
                        }
                                        .accessibilityLabel("Look back at recent activity")
                    }
                    Button {
                        Task { await state.loadBoardEvents(force: true) }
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
                await state.loadBoardEvents(force: true)
                state.markNotificationsRead()
            }
        }
    }
}
