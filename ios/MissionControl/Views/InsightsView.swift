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
            Section("Board snapshot") {
                HStack {
                    Text("Board")
                    Spacer()
                    FeedStatusView(feed: boardFeed)
                }
                HStack {
                    Text("Agents")
                    Spacer()
                    FeedStatusView(feed: state.agentsFeed)
                }
                HStack {
                    Text("Events")
                    Spacer()
                    FeedStatusView(feed: state.notificationsFeed)
                }
                Text("This view summarizes only the records loaded from the selected source.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Tasks by status") {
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
                    Label("Archived", systemImage: "archivebox")
                    Spacer()
                    Text("\(statusCounts[.archived, default: 0])")
                }
                Text("Done and archived are separate from the open work above.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("What needs you") {
                Text("Latest \(attention.loadedEventCount) activity events loaded for this view.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if attention.blocked.isEmpty && attention.review.isEmpty && attention.terminalFailures.isEmpty {
                    Text(state.notificationsFeed.status == .capabilityOff
                         ? "No blocked or review tasks are on this board. Recent activity isn't turned on, so unexpected failures weren't checked."
                         : "No current blocked or review tasks, or recent unexpected failures, were found in the loaded data.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                if !attention.blocked.isEmpty {
                    Text("Blocked")
                        .font(.subheadline.bold())
                    ForEach(attention.blocked) { taskLink($0) }
                }
                if !attention.review.isEmpty {
                    Text("Review")
                        .font(.subheadline.bold())
                    ForEach(attention.review) { taskLink($0) }
                }
                if !attention.approvalRequired.isEmpty {
                    Text("Approval requests · a review note on a task that's currently blocked")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    ForEach(attention.approvalRequired) { taskLink($0) }
                }
                if !attention.terminalFailures.isEmpty {
                        Text("Recent unexpected failures · current tasks only")
                        .font(.subheadline.bold())
                    ForEach(attention.terminalFailures) { event in
                        activityLink(event: event, label: NativeHumanCopy.eventLabel(event.type))
                    }
                }
            }

            Section("Who is working on what") {
                if workload.isEmpty {
                    Text("No open tasks were loaded.")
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
                                    Text("\(profile.team) · \(profile.source)")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                } else {
                                    Text("Source not mapped")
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

            Section("Tenant (as recorded)") {
                if tenants.isEmpty {
                    Text("No tenant values were loaded.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(tenants) { item in
                        LabeledContent(item.tenant, value: "\(item.count)")
                    }
                }
            }

            Section("Recent activity") {
                Text("Showing the latest \(state.boardEvents.count) activity events loaded, not the full history.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if state.notificationsFeed.status == .capabilityOff {
                    Text("Recent activity isn't turned on for this environment.")
                        .foregroundStyle(.secondary)
                } else if activity.isEmpty {
                    Text("No finished, blocked, approval, or unexpected-failure activity appears in these loaded events.")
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
        .navigationTitle("Insights")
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
