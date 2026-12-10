import SwiftUI

struct AgentsView: View {
    @EnvironmentObject private var state: AppState

    var body: some View {
        NavigationStack {
            List {
                Section {
                    FeedStatusView(feed: state.agentsFeed)
                    if let error = state.agentsFeed.error {
                        Text(error)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }
                if state.agents.isEmpty {
                    Section {
                        Text(state.isLoadingAgents ? "Loading agents…" : "No agents are available.")
                            .foregroundStyle(.secondary)
                    }
                }
                ForEach(state.agents) { agent in
                    Section {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(agent.name)
                                    .font(.headline)
                                Spacer()
                                Text(agent.availability.uppercased())
                                    .font(.caption.bold())
                                    .foregroundStyle(agent.availability.lowercased() == "available" ? Color.green : Color.secondary)
                            }
                            Text(agent.role)
                                .font(.subheadline)
                            Text(agent.description)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            if let requestID = agent.currentRequestId {
                                let request = state.requests.first { $0.id == requestID }
                                NavigationLink {
                                    RequestDetailView(requestID: requestID, initialRequest: request)
                                } label: {
                                    Label(request?.title ?? "Open task \(requestID)", systemImage: "arrow.turn.down.right")
                                        .font(.caption)
                                }
                            }
                            HStack {
                                if let runs = agent.runCount { Text("Runs \(runs)") }
                                if let done = agent.doneCount { Text("Done \(done)") }
                                if let failed = agent.failedCount { Text("Failed \(failed)") }
                            }
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            if let lastActive = agent.lastActive {
                                Text("Last active \(lastActive)")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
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
        }
    }
}

struct NotificationsView: View {
    @EnvironmentObject private var state: AppState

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
                        Text(error)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }
                if state.notifications.isEmpty {
                    Section {
                        Text(state.isLoadingNotifications
                             ? "Loading activity…"
                             : "No notification-worthy activity is available.")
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
                                    Text(notification.notificationClass.label)
                                        .font(.caption.bold())
                                        .foregroundStyle(notification.notificationClass == .failed ? Color.red : Color.accentColor)
                                    Spacer()
                                    Text(notification.createdAt)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Text(notification.taskTitle)
                                    .font(.headline)
                                Text(notification.message)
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
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task { await state.loadBoardEvents() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(state.isLoadingNotifications)
                }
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
            .refreshable {
                await state.loadBoardEvents()
                state.markNotificationsRead()
            }
        }
    }
}

private extension HermesNotificationClass {
    var label: String {
        switch self {
        case .completed: "Completed"
        case .failed: "Failed"
        case .blocked: "Blocked"
        case .approvalRequired: "Approval required"
        }
    }
}
