import SwiftUI

struct InsightsView: View {
    @EnvironmentObject private var state: AppState

    private var statusCounts: [HermesRequestStatus: Int] {
        NativeInsights.statusCounts(state.requests)
    }

    private var attention: InsightNeedsAttention {
        NativeInsights.needsAttention(requests: state.requests, events: state.boardEvents)
    }

    private var workload: [InsightWorkload] {
        NativeInsights.workload(state.requests)
    }

    private var activity: [InsightActivity] {
        NativeInsights.worthyActivity(state.boardEvents)
    }

    private var tenants: [InsightTenantCount] {
        NativeInsights.tenantCounts(state.requests)
    }

    private var boardFeed: NativeFeedState {
        let status: NativeFeedStatus
        switch state.connection {
        case .live: status = .live
        case .cached: status = .cached
        case .offline: status = .offline
        case .simulated: status = .demo
        }
        return NativeFeedState(
            status: status,
            fetchedAt: state.fetchedAt,
            error: state.connection == .cached || state.connection == .offline ? state.statusDetail : nil)
    }

    var body: some View {
        List {
            Section("Current board") {
                HStack {
                    Text("Work board")
                    Spacer()
                    FeedStatusView(feed: boardFeed)
                }
                HStack {
                    Text("Agents")
                    Spacer()
                    FeedStatusView(feed: state.agentsFeed)
                }
                HStack {
                    Text("Recent activity")
                    Spacer()
                    FeedStatusView(feed: state.notificationsFeed)
                }
                Text("This includes only information currently loaded from the selected connection.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Tasks by progress") {
                let maximum = max(1, NativeInsights.activeStatuses.map { statusCounts[$0, default: 0] }.max() ?? 0)
                ForEach(NativeInsights.activeStatuses, id: \.self) { status in
                    HStack(spacing: 10) {
                        Text(status.label)
                            .frame(width: 82, alignment: .leading)
                        ProgressView(value: Double(statusCounts[status, default: 0]), total: Double(maximum))
                        Text("\(statusCounts[status, default: 0])")
                            .font(.caption.monospacedDigit())
                            .frame(width: 24, alignment: .trailing)
                    }
                    .accessibilityElement(children: .combine)
                }
                HStack {
                    Label("Done", systemImage: "checkmark.circle")
                    Spacer()
                    Text("\(statusCounts[.done, default: 0])")
                }
                HStack {
                    Label("Put away", systemImage: "archivebox")
                    Spacer()
                    Text("\(statusCounts[.archived, default: 0])")
                }
                Text("Done and put-away tasks are separate from unfinished work above.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Needs your attention") {
                Text("\(attention.loadedEventCount) recent activity items loaded for this view.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if attention.blocked.isEmpty && attention.review.isEmpty && attention.terminalFailures.isEmpty {
                    Text(state.notificationsFeed.status == .capabilityOff
                         ? "No tasks are stuck or waiting for review. Recent activity isn’t available, so unexpected failures weren’t checked."
                         : "No tasks are stuck, waiting for review, or have recent unexpected failures in the loaded information.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                if !attention.blocked.isEmpty {
                    Text("Stuck")
                        .font(.subheadline.bold())
                    ForEach(attention.blocked) { taskLink($0) }
                }
                if !attention.review.isEmpty {
                    Text("Waiting for review")
                        .font(.subheadline.bold())
                    ForEach(attention.review) { taskLink($0) }
                }
                if !attention.approvalRequired.isEmpty {
                    Text("Approval requests · notes on tasks currently marked stuck")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    ForEach(attention.approvalRequired) { taskLink($0) }
                }
                if !attention.terminalFailures.isEmpty {
                        Text("Recent work failures · current tasks only")
                        .font(.subheadline.bold())
                    ForEach(attention.terminalFailures) { event in
                        activityLink(event: event, label: NativeHumanCopy.eventLabel(event.type))
                    }
                }
            }

            Section("Agents and their work") {
                if workload.isEmpty {
                    Text("No unfinished tasks are loaded.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(workload) { row in
                        HStack(spacing: 9) {
                            PixelCharacterView(
                                look: AgentRoster.profile(callsign: row.assignee)?.look
                                    ?? AgentRoster.fallbackLook(for: row.assignee),
                                size: CGSize(width: 34, height: 42))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(AgentRoster.profile(callsign: row.assignee)?.callsign.capitalized ?? row.assignee.capitalized)
                                    .font(.subheadline.bold())
                                if let profile = AgentRoster.profile(callsign: row.assignee) {
                                    Text("\(profile.team) · \(LivingOfficeCopy.roleLabel(profile.source))")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                } else {
                                        Text("Agent details not available")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            Text(row.group.label)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text("\(row.count)")
                                .font(.caption.monospacedDigit().bold())
                        }
                    }
                }
            }

            Section("Workspaces") {
                if tenants.isEmpty {
                    Text("No workspace names were loaded.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(tenants) { item in
                        LabeledContent(item.tenant, value: "\(item.count)")
                    }
                }
            }

            Section("Recent activity") {
                Text("Showing the latest \(state.boardEvents.count) activity items available, not the full history.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if state.notificationsFeed.status == .capabilityOff {
                    Text("Recent activity isn’t available for this connection.")
                        .foregroundStyle(.secondary)
                } else if activity.isEmpty {
                    Text("No finished work, tasks marked stuck or awaiting review, or unexpected failures appear in these activity records.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(activity) { item in
                        NavigationLink {
                            RequestDetailView(
                                requestID: item.event.taskId,
                                initialRequest: state.requests.first { $0.id == item.event.taskId })
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(item.displayLabel)
                                        .font(.caption.bold())
                                    Spacer()
                                    Text(HumanTimeFormatter.label(item.event.createdAt))
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Text(item.event.taskTitle)
                                    .font(.subheadline)
                                Text(item.event.message)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(3)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("Overview")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task { await loadData() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .disabled(state.isRefreshing || state.isLoadingAgents || state.isLoadingNotifications)
            }
        }
        .task { await loadData() }
        .onChange(of: state.source) { _, _ in
            Task { await loadData() }
        }
        .refreshable { await loadData() }
    }

    @ViewBuilder
    private func taskLink(_ request: HermesRequest) -> some View {
        NavigationLink {
            RequestDetailView(requestID: request.id, initialRequest: request)
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text(request.title)
                    .font(.subheadline)
                Text("\(NativeHumanCopy.assigneeDisplayName(request.assignee)) · \(request.status.label)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func activityLink(event: HermesBoardEvent, label: String) -> some View {
        NavigationLink {
            RequestDetailView(
                requestID: event.taskId,
                initialRequest: state.requests.first { $0.id == event.taskId })
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text("\(label) · \(event.taskTitle)")
                    .font(.subheadline)
                Text(event.message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func loadData() async {
        await state.refresh()
        await state.loadAgents()
        await state.loadBoardEvents()
    }
}
